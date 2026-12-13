module top (
    input logic clk,
    input logic colorEncA, colorEncB, xEncA, xEncB, yEncA, yEncB, thiccEncA, thiccEncB,
    input logic [3:0] buttons,
    output logic [5:0] RGB,
    output logic HSYNC,
    output logic VSYNC,
    // microSD adapter, SPI mode (pins in pins.pcf)
    output logic sdCs,     // chip select, active low
    output logic sdSck,    // SPI clock
    output logic sdMosi,   // FPGA -> card
    input  logic sdMiso,   // card -> FPGA (pulled up in pins.pcf)
    // Onboard RGB LED (SD card status). Driven through SB_RGBA_DRV below.
    output logic ledRed,
    output logic ledGreen,
    output logic ledBlue
);

    logic pixclk;

    logic pllLocked;
    mypll pll(.clock_in(clk), .clock_out(pixclk), .locked(pllLocked));

    // Reset while the PLL is not locked: until then pixclk may be irregular.
    // LOCK is not synchronous to pixclk, so it goes through 2 flip-flops.
    // The flip-flops start at 1, so rst is high right after configuration.
    logic [1:0] rstSync = 2'b11;
    logic rst;
    always_ff @(posedge pixclk)
        rstSync <= {rstSync[0], ~pllLocked};
    assign rst = rstSync[1];
    logic valid;
    logic [9:0] row, col, cursorXRaw, cursorYRaw, cursorX, cursorY;
    logic [2:0] thiccness, thiccnessRaw;
    logic [5:0] color;
    logic [1:0] fileSelect = 2'd0;   // which save file (canvas) is active

    // SD save: canvas host port <-> sd_saver (declared here: used by the canvas below)
    logic       saveBusy;
    logic       pixReq, pixValid;
    logic [7:0] pixX, pixY;
    logic [5:0] pixColor;
    logic [1:0] saveFile = 2'd0;    // canvas being saved (fixed during the save)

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
                        .hostReq(pixReq), .hostWe(1'b0), .hostFile(saveFile), .hostX(pixX),
                        .hostY(pixY), .hostWdata(6'd0), .hostAck(pixValid), .hostRdata(pixColor));

    vga myvga(.pixclk(pixclk), .valid(valid), .row(row), .col(col), .vsync(vsync), .hsync(hsync));
    // Register every VGA output so the pins change once, cleanly, on each pixel
    // clock. Without this the pins show the color logic while it is still
    // settling, which shows up as streaks on screen. The syncs get the same
    // 1-clock delay as the color, so the image stays lined up.
    always_ff @(posedge pixclk) begin
        RGB   <= rgb;
        HSYNC <= ~hsync;
        VSYNC <= ~vsync;
    end

    // Save-file select: buttons[1] steps 0 -> 1 -> 2 -> 0 (three canvases).
    // The button goes through buttonPress (synchronize + debounce) and
    // fileSelect updates on pixclk, so it can never change mid-pixel. The
    // button is NOT used as a clock: it bounces, and it is unrelated to pixclk.
    localparam logic [1:0] LAST_FILE = 2'd2;

    logic nextFile;
    buttonPress #(.CLK_HZ(25_175_000)) fileBtn(.clk(pixclk), .btn_raw(buttons[1]),
                        .pressed(nextFile));

    // No file switching while a save runs: the save reads the file it started on.
    always_ff @(posedge pixclk) begin
        if (nextFile && !saveBusy)
            fileSelect <= (fileSelect == LAST_FILE) ? 2'd0 : fileSelect + 2'd1;
    end

    // ---------------- SD card ----------------
    // sd_controller initializes the card (retrying every second on failure)
    // and reads 512-byte blocks for fat32_locator, which finds the FAT32
    // filesystem. Status on the onboard RGB LED:
    //   blue = working, green = card ready AND all 16 DRAWxx.BMP files found,
    //   red blinks = error, count = stage (1-5 card, 6-9 filesystem/files,
    //   10 write failed).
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

    // Filesystem: finds DRAW01..DRAW16.BMP and keeps each file's first
    // sector in a table (looked up with slotSel).
    logic        fsReady;
    logic [3:0]  fsErr;
    logic [31:0] fsDataStart, fsRootCluster;
    logic [7:0]  fsSecPerClus;
    logic [3:0]  slotSel;           // which DRAWxx file to look up
    logic [31:0] slotLba;

    fat32_locator #(.CLK_HZ(25_175_000)) fat (
        .clk(pixclk), .rst(rst), .sdReady(sdReady), .sdErr(sdErr),
        .rdStart(sdRdStart), .rdLba(sdRdLba), .rdData(sdRdData),
        .rdValid(sdRdValid), .rdDone(sdRdDone),
        .fsReady(fsReady), .fsErr(fsErr), .dataStart(fsDataStart),
        .secPerClus(fsSecPerClus), .rootCluster(fsRootCluster),
        .slotSel(slotSel), .slotLba(slotLba));

    // SD step 6: buttons[0] saves the canvas on screen, file f (0..2), into
    // DRAW0(f+1).BMP. Accepted only while the files are found (LED green)
    // and no save is running. (Steps 7-8 add loading and automatic saves.)
    // The pixels come from the canvas host port (phase 2 of its memory slot).
    logic saveBtn;
    buttonPress #(.CLK_HZ(25_175_000)) saveButton(.clk(pixclk), .btn_raw(buttons[0]),
                        .pressed(saveBtn));


    // The slot table answers one clock after slotSel, so slotSel follows the
    // file on screen all the time and slotLba is ready when the button comes.
    assign slotSel = {2'b00, fileSelect};
    always_ff @(posedge pixclk)
        if (saveBtn && fsReady && !saveBusy) saveFile <= fileSelect;

    sd_saver saver (
        .clk(pixclk), .rst(rst),
        .start(saveBtn && fsReady), .fileLba(slotLba),
        .busy(saveBusy),
        /* verilator lint_off PINCONNECTEMPTY */
        .done(), .failed(),     // the LED shows the result (green / error 10)
        /* verilator lint_on PINCONNECTEMPTY */
        .sdReady(sdReady), .sdErr(sdErr),
        .wrStart(sdWrStart), .wrLba(sdWrLba), .wrReq(sdWrReq), .wrData(sdWrData),
        .wrValid(sdWrValid), .wrDone(sdWrDone),
        .pixReq(pixReq), .pixX(pixX), .pixY(pixY), .pixValid(pixValid), .pixColor(pixColor));

    // A card error (1-5, 10) comes first: while the card is down, the
    // filesystem error (if any) is stale.
    logic [3:0] statusErr;
    assign statusErr = (sdErr != 4'd0) ? sdErr : fsErr;

    // Green = files found and idle; blue while a save runs.
    logic ledR, ledG, ledB;
    sd_status_led #(.CLK_HZ(25_175_000)) sdLed (
        .clk(pixclk), .rst(rst), .ready(fsReady && !saveBusy), .errCode(statusErr),
        .red(ledR), .green(ledG), .blue(ledB));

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
