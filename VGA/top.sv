/*
//---------------------------------------------
// File:    top.sv
// Author:  Steven Bagade, Reid Eichberg, Sean Ozalpasan, Winslow Proctor, and Claude
// Description: The over-arching driver file for the etch-a-sketch
//---------------------------------------------
*/

module top (
    //inputs: clk, all rotary encoder bits and buttons
    input logic clk,
    input logic colorEncA, colorEncB, xEncA, xEncB, yEncA, yEncB, thiccEncA, thiccEncB,
    input logic [3:0] buttons,

    //VGA outputs, pixel color and sync
    output logic [5:0] RGB,
    output logic HSYNC,
    output logic VSYNC,

    //microSD adapter, SPI mode
    output logic sdCs,     // chip select, active low
    output logic sdSck,    // SPI clock
    output logic sdMosi,   // FPGA to card
    input  logic sdMiso,   // card to FPGA

    //Onboard RGB LED for SD card status
    output logic ledRed,
    output logic ledGreen,
    output logic ledBlue,

    //IMU (Shake-To-Erase), UART-RVC mode
    input  logic imuRx,    // from the sensor's SDA pin (its serial TX)
    output logic imuRstN   // to the sensor's RST pin, active low
);

    //sets up the VGA pixel clock
    logic pixclk;
    logic pllLocked;
    mypll pll(.clock_in(clk), .clock_out(pixclk), .locked(pllLocked));

    //Resets SRAM so canvas is white and not a rainbow mess
    //Reset while the PLL is not locked: until then pixclk may be irregular.
    //pllLocked is not synchronous to pixclk, so it goes through 2 flip-flops.
    //The flip-flops start at 1, so rst is high at the beginning.
    logic [1:0] rstSync = 2'b11;
    logic rst;
    always_ff @(posedge pixclk)
        rstSync <= {rstSync[0], ~pllLocked};
    assign rst = rstSync[1];

    //all necessary variables for what is happening on screen
    logic valid;
    logic [9:0] row, col, cursorXRaw, cursorYRaw, cursorX, cursorY;
    logic [2:0] thiccness, thiccnessRaw;
    logic [5:0] color;
    logic [1:0] fileSelect; // canvas file on screen (when no SD card)

    //left HUD: save slots + SD status
    logic [3:0] hudSlot;
    logic [4:0] hudNum;
    logic [5:0] hudStatus;

    //SD save/load, canvas host port
    logic       saveBusy, loadBusy;
    logic       pixReq, pixValid;          // sd_saver reads pixels
    logic [7:0] pixX, pixY;
    logic [5:0] pixColor;
    logic       ldReq, ldAck;              // sd_loader writes pixels
    logic [7:0] ldX, ldY;
    logic [5:0] ldColor;
    // With a card, saves and loads always use canvas file 0 (the working
    // canvas: see slot_manager.sv).

    logic       erBusy, erReq, erWe, erAck; // canvas_eraser (Shake-To-Erase)
    logic [7:0] erX, erY;
    logic [5:0] erWdata;

    // One canvas host port, three users (saver reads, loader writes, eraser
    // reads and writes); they never run at the same time (slot_manager waits
    // for an erase pass, and a pass only starts when nothing else runs).
    logic       hostAck;
    logic [5:0] hostRdata;
    assign pixValid = hostAck && !loadBusy && !erBusy;
    assign ldAck    = hostAck && loadBusy;
    assign erAck    = hostAck && erBusy;
    assign pixColor = hostRdata;

    // Edit mode (buttons[3], press to enter, press again to leave): the pen is
    // up and a blinking marker shows the cursor, so the cursor can be moved
    // around without changing the drawing. Declared here: used by the canvas.
    logic editMode = 1'b0;

    // Host port request from whichever user is running (the saver when none is).
    logic       hostReq, hostWe;
    logic [7:0] hostX, hostY;
    logic [5:0] hostWdata;
    always_comb begin
        if (loadBusy) begin
            hostReq = ldReq;  hostWe = 1'b1; hostX = ldX;  hostY = ldY;  hostWdata = ldColor;
        end else if (erBusy) begin
            hostReq = erReq;  hostWe = erWe; hostX = erX;  hostY = erY;  hostWdata = erWdata;
        end else begin
            hostReq = pixReq; hostWe = 1'b0; hostX = pixX; hostY = pixY; hostWdata = ldColor;
        end
    end

    //outputs to the display
    logic [5:0] rgb;
    logic hsync, vsync;

    rotaryEncoder colorEnc(.clk(pixclk), .a_raw(colorEncA),
                    .b_raw(colorEncB), .out(color));

    // The canvas is 480x360 screen pixels, drawn as 2x2 blocks (canvas.sv
    // compares cursor to col/2, row/2), so the cursor lives on a 240x180 grid.
    localparam int CANVAS_W = 240;
    localparam int CANVAS_H = 180;

    rotaryEncoder xEnc(.clk(pixclk), .a_raw(xEncA),
                        .b_raw(xEncB), .out(cursorXRaw));

    rotaryEncoder yEnc(.clk(pixclk), .a_raw(yEncA),
                        .b_raw(yEncB), .out(cursorYRaw));

    rotaryEncoder thiccEnc(.clk(pixclk), .a_raw(thiccEncA),
                            .b_raw(thiccEncB), .out(thiccnessRaw));

    // cap turns each raw encoder count into a cursor position that starts in
    // the middle of the canvas and wraps around at the edges.
    wrap #(.INIT(CANVAS_W / 2)) xLimit(.clk(pixclk), .lim(10'(CANVAS_W)),
                        .in(cursorXRaw), .out(cursorX));

    wrap #(.INIT(CANVAS_H / 2)) yLimit(.clk(pixclk), .lim(10'(CANVAS_H)),
                        .in(cursorYRaw), .out(cursorY));

    cap #(.INIT(0)) thiccLimit(.clk(pixclk), .lim(10'd8),
                        .in(thiccnessRaw), .out(thiccness));

    pattern_gen screen(.clk(pixclk), .rst(rst), .cursorX(cursorX),
                        .cursorY(cursorY), .color(color), .thiccness(thiccness),
                        .valid(valid), .row(row), .col(col), .rgb(rgb), .file(fileSelect),
                        // pen up while loading / erasing / in edit mode
                        .penDown(!loadBusy && !erBusy && !editMode),
                        .editMode(editMode),
                        .hostReq(hostReq), .hostWe(hostWe),
                        // the eraser works on the canvas on screen (file 0 with a card)
                        .hostFile(erBusy ? fileSelect : 2'd0),
                        .hudSlot(hudSlot), .hudNum(hudNum), .hudStatus(hudStatus),
                        .hostX(hostX), .hostY(hostY),
                        .hostWdata(hostWdata), .hostAck(hostAck), .hostRdata(hostRdata));

    vga myvga(.pixclk(pixclk), .valid(valid), .row(row), .col(col), .vsync(vsync), .hsync(hsync));
    // Register every VGA output so the pins change once, cleanly, on each pixel
    // clock. Without this the pins show the color logic while it is still
    // settling, which shows up as streaks on screen.
    // rgb itself is already 1 clock behind (row, col) (pattern_gen registers
    // the colors before its final mux, for timing), so the syncs go through
    // 2 registers to match the color's total 2-clock delay; otherwise the
    // image would shift 1 pixel against the syncs.
    logic hsyncQ, vsyncQ;
    always_ff @(posedge pixclk) begin
        hsyncQ <= ~hsync;
        vsyncQ <= ~vsync;
        RGB    <= rgb;
        HSYNC  <= hsyncQ;
        VSYNC  <= vsyncQ;
    end

    // buttons[1] = next save slot (slot_manager below). The button goes
    // through buttonPress (synchronize + debounce) and is NOT used as a clock:
    // it bounces, and it is unrelated to pixclk.
    logic nextFile;
    buttonPress #(.CLK_HZ(25_175_000)) fileBtn(.clk(pixclk), .btn_raw(buttons[1]),
                        .pressed(nextFile));

    // ---------------- SD card ----------------
    // sd_controller initializes the card (retrying every second on failure)
    // and reads/writes 512-byte blocks. fat32_locator finds the DRAW01..16.BMP
    // files. slot_manager then keeps one of the 16 drawings in the working
    // canvas: buttons[1] saves it (if changed) and loads the next one, it is
    // autosaved every 3 s if changed, and buttons[0] saves it right away.
    // Status on the onboard RGB LED:
    //   blue  = working (card start-up, loading, saving)
    //   green = card ready, files found, drawings loaded, idle
    //   red blinks = error, count = stage (1-5 card, 6-9 filesystem/files,
    //   10 write failed, 11 a DRAWxx.BMP was not ours: skipped, canvas kept)
    logic        sdReady;
    logic [3:0]  sdErr;
    logic        sdRdStart, sdRdValid, sdRdDone;
    logic [31:0] sdRdLba;
    logic [7:0]  sdRdData;
    logic        sdWrStart, sdWrReq, sdWrValid, sdWrDone;
    logic [31:0] sdWrLba;
    logic [7:0]  sdWrData;

    sd_controller #(.CLK_HZ(25_175_000)) sd (
        .clk(pixclk), .rst(rst),
        .sdCs(sdCs), .sdSck(sdSck), .sdMosi(sdMosi), .sdMiso(sdMiso),
        .ready(sdReady), .errCode(sdErr),
        .rdStart(sdRdStart), .rdLba(sdRdLba), .rdData(sdRdData),
        .rdValid(sdRdValid), .rdDone(sdRdDone),
        .wrStart(sdWrStart), .wrLba(sdWrLba), .wrReq(sdWrReq), .wrData(sdWrData),
        .wrValid(sdWrValid), .wrDone(sdWrDone));

    // The read port has two users: fat32_locator (at card start-up) and
    // sd_loader (afterwards). They never read at the same time: the loader
    // only runs once the locator has finished (fsReady).
    logic        fatRdStart, ldRdStart;
    logic [31:0] fatRdLba, ldRdLba;
    assign sdRdStart = fatRdStart | ldRdStart;
    assign sdRdLba   = loadBusy ? ldRdLba : fatRdLba;

    // Filesystem: finds DRAW01..DRAW16.BMP and keeps each file's first
    // sector in a table (looked up with slotSel, answer one clock later).
    logic        fsReady;
    logic [3:0]  fsErr;
    logic [31:0] fsDataStart, fsRootCluster;
    logic [7:0]  fsSecPerClus;
    logic [3:0]  slotSel;
    logic [31:0] slotLba;

    fat32_locator #(.CLK_HZ(25_175_000)) fat (
        .clk(pixclk), .rst(rst), .sdReady(sdReady), .sdErr(sdErr),
        .rdStart(fatRdStart), .rdLba(fatRdLba), .rdData(sdRdData),
        .rdValid(sdRdValid), .rdDone(sdRdDone),
        .fsReady(fsReady), .fsErr(fsErr), .dataStart(fsDataStart),
        .secPerClus(fsSecPerClus), .rootCluster(fsRootCluster),
        .slotSel(slotSel), .slotLba(slotLba));

    // ---- which drawing is where, and when to save / load it ----
    logic loadStart, loadDone, loadBad, loadFailed;
    logic saveBtn, saveStart, saveDone, saveFailed;
    logic smBusy, sdMode;
    logic [3:0] slot;

    buttonPress #(.CLK_HZ(25_175_000)) saveButton(.clk(pixclk), .btn_raw(buttons[0]),
                        .pressed(saveBtn));

    // buttons[3] (pin 36): edit mode on / off. Same treatment as the other
    // buttons: synchronized and debounced, one pulse per press. (buttons[3]
    // used to clear the canvas; Shake-To-Erase does that job now.)
    logic modeBtn;
    buttonPress #(.CLK_HZ(25_175_000)) modeButton(.clk(pixclk), .btn_raw(buttons[3]),
                        .pressed(modeBtn));

    always_ff @(posedge pixclk) begin
        if (rst)          editMode <= 1'b0;
        else if (modeBtn) editMode <= ~editMode;
    end

    // "The drawing may have changed": the brush always paints under the
    // cursor (unless the pen is up), so only a change of cursor, color or
    // thickness can change it, and only while the pen is down. In edit mode
    // none of that touches the canvas, so none of it counts. Leaving edit mode
    // puts the pen down again: the brush paints at the cursor right then, so
    // that counts as a change. So does a Shake-To-Erase pass that changed at
    // least one pixel (passes over an already white canvas don't count, so
    // shaking a blank canvas doesn't cause an autosave every 3 s).
    logic [9:0] lastX, lastY;
    logic [5:0] lastColor;
    logic [2:0] lastThicc;
    logic       edit, editModeQ;
    logic       erDone, erChanged;           // canvas_eraser, below
    always_ff @(posedge pixclk) begin
        lastX     <= cursorX;
        lastY     <= cursorY;
        lastColor <= color;
        lastThicc <= thiccness;
        editModeQ <= editMode;
        edit <= (!editMode && ((cursorX != lastX) || (cursorY != lastY) ||
                               (color != lastColor) || (thiccness != lastThicc)))
             || (editModeQ && !editMode)     // just left edit mode
             || (erDone && erChanged);       // a shaken canvas gets autosaved too
    end

    // ---------------- Shake-To-Erase ----------------
    // Shaking garbles the canvas on screen a little more with every step,
    // until it is white (canvas_eraser.sv). Two kinds of step:
    //   fade : eraseStep from imu_top, ~1/s light shake, ~3/s hard. A random
    //          half of the drawn pixels gets one step whiter (every 4th
    //          fade: all of them), so it is white after at most 12 fades.
    //   drip : shiftStep from shift_pacer, 5/s light, 10/s hard. A random
    //          half of the drawn pixels moves down one row.
    // A disconnected IMU never erases (imu_top holds its detector in reset
    // without packets, so shakeLevel stays 0).
    localparam int IMU_CLK_HZ = 25_175_000;

    // Power-up: hold the sensor in reset for the first ~10 ms after
    // configuration, so it restarts (and reads its P0 = UART-RVC mode pin)
    // with the FPGA already listening. The counter starts at 0 at
    // configuration and stops at the end.
    localparam int IMU_RST_CLKS = IMU_CLK_HZ / 100;              // 10 ms
    localparam int IMU_RST_W    = $clog2(IMU_RST_CLKS + 1);
    logic [IMU_RST_W-1:0] imuRstCnt = '0;
    always_ff @(posedge pixclk)
        if (imuRstCnt != IMU_RST_W'(IMU_RST_CLKS)) imuRstCnt <= imuRstCnt + 1'b1;
    assign imuRstN = (imuRstCnt == IMU_RST_W'(IMU_RST_CLKS));

    // Only erase_step and shake_level are used. The other outputs (angles,
    // ...) are left open; yosys removes the logic that only fed them.
    logic       eraseStep, shiftStep;
    logic [1:0] shakeLevel;
    imu_top #(.CLK_HZ(IMU_CLK_HZ)) imu (
        .clk(pixclk), .rst(rst), .imu_rx(imuRx),
        .erase_step(eraseStep),
        .shake_level(shakeLevel), .shake_active(), .shake_strength(), .imu_alive(),
        .accel_x(), .accel_y(), .accel_z(), .yaw(), .pitch(), .roll(),
        .link_err());

    shift_pacer #(.CLK_HZ(IMU_CLK_HZ), .LIGHT_PER_S(5), .HARD_PER_S(10)) dripPacer (
        .clk(pixclk), .rst(rst), .shakeLevel(shakeLevel), .shiftStep(shiftStep));

    // A pass only starts when nothing else uses the host port (no save or
    // load running or about to start). A step that arrives meanwhile is held
    // by the eraser and runs afterwards.
    logic erStart;
    canvas_eraser eraser (
        .clk(pixclk), .rst(rst),
        .fadeStep(eraseStep), .shiftStep(shiftStep),
        .canStart(!smBusy && !saveBusy && !loadBusy),
        .starting(erStart), .busy(erBusy), .done(erDone), .changed(erChanged),
        .pixReq(erReq), .pixWe(erWe), .pixX(erX), .pixY(erY),
        .pixWdata(erWdata), .pixAck(erAck), .pixRdata(hostRdata));

    slot_manager #(.CLK_HZ(25_175_000)) slots (
        .clk(pixclk), .rst(rst),
        .nextBtn(nextFile), .saveBtn(saveBtn), .edit(edit), .fsReady(fsReady),
        .clearBusy(erBusy || erStart),    // an erase pass uses the host port: wait
        .saveStart(saveStart), .loadStart(loadStart),
        .saveBusy(saveBusy), .saveDone(saveDone), .saveFailed(saveFailed),
        .loadBusy(loadBusy), .loadDone(loadDone), .loadBad(loadBad), .loadFailed(loadFailed),
        .lookupSlot(slotSel), .slot(slot), .file(fileSelect),
        .sdMode(sdMode), .busy(smBusy));

    // HUD: 16 icons with a card (the selected slot highlighted), else the
    // 3 on-chip canvases.
    assign hudSlot = sdMode ? slot : {2'b00, fileSelect};
    assign hudNum  = sdMode ? 5'd16 : 5'd3;

    sd_loader loader (
        .clk(pixclk), .rst(rst),
        .start(loadStart), .fileLba(slotLba),
        .busy(loadBusy), .done(loadDone), .badFile(loadBad), .failed(loadFailed),
        .sdReady(sdReady), .sdErr(sdErr),
        .rdStart(ldRdStart), .rdLba(ldRdLba), .rdData(sdRdData),
        .rdValid(sdRdValid), .rdDone(sdRdDone),
        .pixReq(ldReq), .pixX(ldX), .pixY(ldY), .pixColor(ldColor), .pixAck(ldAck));

    sd_saver saver (
        .clk(pixclk), .rst(rst),
        .start(saveStart), .fileLba(slotLba),
        .busy(saveBusy), .done(saveDone), .failed(saveFailed),
        .sdReady(sdReady), .sdErr(sdErr),
        .wrStart(sdWrStart), .wrLba(sdWrLba), .wrReq(sdWrReq), .wrData(sdWrData),
        .wrValid(sdWrValid), .wrDone(sdWrDone),
        .pixReq(pixReq), .pixX(pixX), .pixY(pixY), .pixValid(pixValid), .pixColor(pixColor));

    // A file that isn't ours was skipped: show error 11 until the next save
    // (which rewrites a valid file).
    logic badFileSeen = 1'b0;
    always_ff @(posedge pixclk) begin
        if (rst || saveStart) badFileSeen <= 1'b0;
        else if (loadBad)     badFileSeen <= 1'b1;
    end

    // Card errors (1-5, 10) first: while the card is down, the others are stale.
    logic [3:0] statusErr;
    always_comb begin
        if      (sdErr != 4'd0) statusErr = sdErr;
        else if (fsErr != 4'd0) statusErr = fsErr;
        else if (badFileSeen)   statusErr = 4'd11;
        else                    statusErr = 4'd0;
    end

    logic ledR, ledG, ledB;
    sd_status_led #(.CLK_HZ(25_175_000)) sdLed (
        .clk(pixclk), .rst(rst),
        .ready(fsReady && sdMode && !smBusy && !badFileSeen),
        .errCode(statusErr),
        .red(ledR), .green(ledG), .blue(ledB));

    // The HUD status bar shows the same color as the LED.
    assign hudStatus = {ledR, ledR, ledG, ledG, ledB, ledB};

    // The LED pins (39-41) are current-sink outputs that only work through
    // the iCE40's LED driver. Lowest current setting: plenty bright.
    SB_RGBA_DRV #(
        .CURRENT_MODE("0b1"),         // half-current mode
        .RGB0_CURRENT("0b000001"),
        .RGB1_CURRENT("0b000001"),
        .RGB2_CURRENT("0b000001")
    ) rgbDriver (
        .CURREN(1'b1), .RGBLEDEN(1'b1),
        .RGB0PWM(ledG), .RGB1PWM(ledB), .RGB2PWM(ledR),
        .RGB0(ledGreen), .RGB1(ledBlue), .RGB2(ledRed));

endmodule
