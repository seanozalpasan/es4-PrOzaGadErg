// Self-checking testbench for sd_loader.
// Chain: sd_loader -> sd_controller -> sd_card_model, plus a stand-in canvas:
// a memory canvasMem[file][y][x] that acknowledges each write after a delay
// (1..8 clocks normally, like canvas.sv; much longer for the overrun test).
// The card holds a real save file (header from bmp_header + pixels in the
// saver's bottom-up order) at the sectors of DRAW01 on Sean's card.
`timescale 1ns/1ps

module sd_loader_tb;

    localparam int CLK_HZ = 25_175_000;
    localparam int W = 240, H = 180;
    localparam int HEADER_BYTES = 310;
    localparam int FILE_BYTES   = HEADER_BYTES + W * H;
    localparam int SECTORS      = 85;
    localparam logic [31:0] FILE_LBA = 32'd34928;

    logic clk = 0;
    logic rst = 1;
    logic sdCs, sdSck, sdMosi, sdMiso;
    logic sdReady;
    logic [3:0] sdErr;
    logic rdStart, rdValid, rdDone;
    logic [31:0] rdLba;
    logic [7:0] rdData;
    logic start = 0;
    logic busy, done, badFile, failed;
    logic pixReq, pixAck = 0;
    logic [7:0] pixX, pixY;
    logic [5:0] pixColor;
    int errors = 0;

    sd_controller #(.CLK_HZ(CLK_HZ), .POWERUP_US(20), .ACMD41_TIMEOUT_US(3_000),
                    .READ_TIMEOUT_US(500), .WRITE_TIMEOUT_US(500), .RETRY_US(300)) sd (
        .clk(clk), .rst(rst), .sdCs(sdCs), .sdSck(sdSck), .sdMosi(sdMosi),
        .sdMiso(sdMiso), .ready(sdReady), .errCode(sdErr),
        .rdStart(rdStart), .rdLba(rdLba), .rdData(rdData), .rdValid(rdValid), .rdDone(rdDone),
        .wrStart(1'b0), .wrLba(32'd0), .wrData(8'd0), .wrValid(1'b0),
        /* verilator lint_off PINCONNECTEMPTY */
        .wrReq(), .wrDone());
        /* verilator lint_on PINCONNECTEMPTY */

    sd_loader #(.WIDTH(W), .HEIGHT(H)) dut (
        .clk(clk), .rst(rst), .start(start), .fileLba(FILE_LBA),
        .busy(busy), .done(done), .badFile(badFile), .failed(failed),
        .sdReady(sdReady), .sdErr(sdErr), .rdStart(rdStart), .rdLba(rdLba),
        .rdData(rdData), .rdValid(rdValid), .rdDone(rdDone),
        .pixReq(pixReq), .pixX(pixX), .pixY(pixY), .pixColor(pixColor), .pixAck(pixAck));

    sd_card_model card (.cs(sdCs), .sck(sdSck), .mosi(sdMosi), .miso(sdMiso));

    logic [8:0] refOff = 0;
    logic [7:0] refByte;
    bmp_header refHeader (.offset(refOff), .data(refByte));

    always #19.86 clk = ~clk;

    // ---------------- stand-in canvas ----------------
    logic [5:0] canvasMem [0:239][0:179];   // [x][y], file being loaded into
    int writes = 0, badCoords = 0, ackDelay = 8;
    initial begin
        forever begin
            @(posedge clk);
            if (pixReq) begin
                int x, y;
                logic [5:0] c;
                x = pixX; y = pixY; c = pixColor;
                if (x >= W || y >= H) badCoords++;
                else canvasMem[x][y] = c;
                writes++;
                repeat (1 + writes % ackDelay) @(posedge clk);
                #1 pixAck = 1;
                @(posedge clk);
                #1 pixAck = 0;
            end
        end
    end

    task automatic canvasFill(input logic [5:0] c);
        for (int x = 0; x < W; x++) for (int y = 0; y < H; y++) canvasMem[x][y] = c;
    endtask

    // ---------------- the file on the card ----------------
    function automatic logic [5:0] pattern(input int x, input int y);
        return 6'(x * 5 + y * 3 + (y >> 3));
    endfunction

    task automatic writeFile();
        for (int b = 0; b < SECTORS * 512; b++) begin
            logic [7:0] v;
            if (b < HEADER_BYTES) begin
                refOff = 9'(b); #0.1; v = refByte;
            end else if (b < FILE_BYTES) begin
                int p, r, x;
                p = b - HEADER_BYTES; r = p / W; x = p % W;
                // Top 2 bits set on some pixels: the loader must ignore them.
                v = {2'(x), pattern(x, H - 1 - r)};
            end else v = 8'h00;
            card.setByte(FILE_LBA + b / 512, b % 512, v);
        end
    endtask

    // ---------------- helpers ----------------
    int doneN = 0, badN = 0, failN = 0;
    always @(posedge clk) begin
        if (done) doneN++;
        if (badFile) badN++;
        if (failed) failN++;
    end

    task automatic check(input string name, input logic ok);
        if (ok) $display("PASS: %s", name);
        else begin
            $display("FAIL: %s", name);
            errors++;
        end
    endtask

    task automatic waitReady();
        realtime t0;
        t0 = $realtime;
        while (!sdReady && ($realtime - t0) < 20_000_000.0) @(posedge clk);
    endtask

    task automatic runLoad();
        realtime t0;
        doneN = 0; badN = 0; failN = 0; writes = 0; badCoords = 0;
        @(negedge clk); start = 1;
        @(negedge clk); start = 0;
        t0 = $realtime;
        while (doneN == 0 && badN == 0 && failN == 0 && ($realtime - t0) < 200_000_000.0)
            @(posedge clk);
        repeat (20) @(posedge clk);
    endtask

    initial begin
        int bad, reads0;
        $dumpvars(0, sd_loader_tb);
        writeFile();
        card.powerCycle();
        repeat (4) @(posedge clk);
        rst = 0;
        waitReady();
        check("card ready", sdReady);

        // ---- 1. Load a good file ----
        canvasFill(6'b010101);
        reads0 = card.cmdCount[17];
        runLoad();
        check("good file: done once, no badFile / failed, not busy",
              doneN == 1 && badN == 0 && failN == 0 && !busy);
        check($sformatf("good file: %0d canvas writes (want 43200), all in range", writes),
              writes == W * H && badCoords == 0);
        check("good file: read 85 sectors", card.cmdCount[17] - reads0 == SECTORS);
        bad = 0;
        for (int x = 0; x < W; x++)
            for (int y = 0; y < H; y++)
                if (canvasMem[x][y] !== pattern(x, y)) begin
                    if (bad < 3) $display("      (%0d,%0d): %b, want %b", x, y, canvasMem[x][y], pattern(x, y));
                    bad++;
                end
        check("good file: every pixel right (rows flipped back, top 2 bits dropped)", bad == 0);

        // ---- 2. File edited on the laptop: header differs -> canvas untouched ----
        card.setByte(FILE_LBA, 18, 8'd239);           // width 239 instead of 240
        canvasFill(6'b010101);
        reads0 = card.cmdCount[17];
        runLoad();
        check("bad header: badFile once, not done", badN == 1 && doneN == 0 && failN == 0);
        check("bad header: no canvas writes at all", writes == 0);
        check("bad header: stopped after sector 0", card.cmdCount[17] - reads0 == 1);
        card.setByte(FILE_LBA, 18, 8'd240);

        // ---- 3. Slow canvas (would lose pixels): overrun is detected ----
        ackDelay = 120;                                // far slower than one byte (~35 clocks)
        runLoad();
        check("canvas too slow: failed (overrun detected, not silent)", failN == 1 && doneN == 0);
        ackDelay = 8;
        waitReady();

        // ---- 4. Card pulled out in the middle ----
        fork
            runLoad();
            begin
                repeat (150_000) @(posedge clk);
                card.present = 0;
            end
        join
        check("card removed mid-load: failed, not done, not busy", failN == 1 && doneN == 0 && !busy);
        card.present = 1;
        card.powerCycle();
        waitReady();

        // ---- 5. Works again afterwards ----
        canvasFill(6'b000000);
        runLoad();
        bad = 0;
        for (int x = 0; x < W; x++) for (int y = 0; y < H; y++)
            if (canvasMem[x][y] !== pattern(x, y)) bad++;
        check("after re-insert: load completes, all pixels right", doneN == 1 && bad == 0);

        if (errors == 0) $display("ALL TESTS PASSED");
        else             $display("%0d TEST(S) FAILED", errors);
        $finish;
    end

endmodule
