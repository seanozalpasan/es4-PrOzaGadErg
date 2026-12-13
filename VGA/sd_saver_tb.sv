// Self-checking testbench for sd_saver.
// Chain: sd_saver -> sd_controller -> sd_card_model, with a test-pattern
// pixel source that answers each pixReq after 1..4 clocks.
// The file goes to sectors 34928 .. 34928+84 (DRAW01 on Sean's card layout).
`timescale 1ns/1ps

module sd_saver_tb;

    localparam int CLK_HZ  = 25_175_000;
    localparam int W = 240, H = 180;
    localparam int HEADER_BYTES = 310;
    localparam int FILE_BYTES   = HEADER_BYTES + W * H;   // 43,510
    localparam int SECTORS      = 85;
    localparam logic [31:0] FILE_LBA = 32'd34928;

    logic clk = 0;
    logic rst = 1;
    logic sdCs, sdSck, sdMosi, sdMiso;
    logic sdReady;
    logic [3:0] sdErr;
    logic wrStart, wrReq, wrValid, wrDone;
    logic [31:0] wrLba;
    logic [7:0] wrData;
    logic start = 0;
    logic busy, done, failed;
    logic pixReq, pixValid = 0;
    logic [7:0] pixX, pixY;
    logic [5:0] pixColor = 0;
    int errors = 0;

    sd_controller #(.CLK_HZ(CLK_HZ), .POWERUP_US(20), .ACMD41_TIMEOUT_US(3_000),
                    .READ_TIMEOUT_US(500), .WRITE_TIMEOUT_US(500), .RETRY_US(300)) sd (
        .clk(clk), .rst(rst), .sdCs(sdCs), .sdSck(sdSck), .sdMosi(sdMosi),
        .sdMiso(sdMiso), .ready(sdReady), .errCode(sdErr),
        .rdStart(1'b0), .rdLba(32'd0),
        /* verilator lint_off PINCONNECTEMPTY */
        .rdData(), .rdValid(), .rdDone(),
        /* verilator lint_on PINCONNECTEMPTY */
        .wrStart(wrStart), .wrLba(wrLba), .wrReq(wrReq), .wrData(wrData),
        .wrValid(wrValid), .wrDone(wrDone));

    sd_saver #(.WIDTH(W), .HEIGHT(H)) dut (
        .clk(clk), .rst(rst), .start(start), .fileLba(FILE_LBA),
        .busy(busy), .done(done), .failed(failed),
        .sdReady(sdReady), .sdErr(sdErr), .wrStart(wrStart), .wrLba(wrLba),
        .wrReq(wrReq), .wrData(wrData), .wrValid(wrValid), .wrDone(wrDone),
        .pixReq(pixReq), .pixX(pixX), .pixY(pixY), .pixValid(pixValid), .pixColor(pixColor));

    sd_card_model card (.cs(sdCs), .sck(sdSck), .mosi(sdMosi), .miso(sdMiso));

    // Reference header (bmp_header has its own testbench against sd_prepare.py).
    logic [8:0] refOff = 0;
    logic [7:0] refByte;
    bmp_header refHeader (.offset(refOff), .data(refByte));

    always #19.86 clk = ~clk;

    // Test pattern: different for every (x, y) and not symmetric, so a
    // flipped or shifted image is caught.
    function automatic logic [5:0] pattern(input int x, input int y);
        return 6'(x * 3 + y * 7 + (x >> 4));
    endfunction

    // Pixel source with a varying delay. Records any out-of-range request.
    int pixRequests = 0, badCoords = 0;
    initial begin
        forever begin
            @(posedge clk);
            if (pixReq) begin
                int x, y;
                x = pixX; y = pixY;
                if (x >= W || y >= H) badCoords++;
                pixRequests++;
                repeat (1 + pixRequests % 4) @(posedge clk);
                #1 pixColor = pattern(x, y); pixValid = 1;
                @(posedge clk);
                #1 pixValid = 0;
            end
        end
    end

    int doneCount = 0, failCount = 0;
    always @(posedge clk) begin
        if (done) doneCount++;
        if (failed) failCount++;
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

    // Wait for done/failed (max 200 ms of simulated time).
    task automatic waitSave();
        realtime t0;
        t0 = $realtime;
        while (doneCount == 0 && failCount == 0 && ($realtime - t0) < 200_000_000.0)
            @(posedge clk);
        @(posedge clk);
    endtask

    // Byte b of the file as stored on the card.
    function automatic logic [7:0] fileByte(input int b);
        return card.getByte(FILE_LBA + b / 512, b % 512);
    endfunction

    initial begin
        int bad;
        $dumpvars(0, sd_saver_tb);
        card.powerCycle();
        repeat (4) @(posedge clk);
        rst = 0;
        waitReady();
        check("card ready", sdReady);

        // ---- 1. A full save ----
        @(negedge clk); start = 1;
        @(negedge clk); start = 0;
        #1;
        check("busy right after start", busy);
        // A second start while busy must be ignored.
        repeat (1000) @(negedge clk);
        start = 1; @(negedge clk); start = 0;
        waitSave();
        check("save: done once, no failure", doneCount == 1 && failCount == 0 && !busy);
        check($sformatf("save: %0d blocks written (want 85)", card.blocksWritten),
              card.blocksWritten == SECTORS);
        check("save: last block at fileLba + 84", card.lastWriteLba == FILE_LBA + 84);
        check($sformatf("save: %0d pixel requests (want 43200), all in range",
                        pixRequests), pixRequests == W * H && badCoords == 0);

        bad = 0;
        for (int i = 0; i < HEADER_BYTES; i++) begin
            refOff = 9'(i); #1;
            if (fileByte(i) !== refByte) bad++;
        end
        check("file bytes 0..309 = BMP header", bad == 0);

        bad = 0;
        for (int r = 0; r < H; r++)              // r = row in the file, 0 = bottom
            for (int x = 0; x < W; x++)
                if (fileByte(HEADER_BYTES + r * W + x) !== {2'b00, pattern(x, H - 1 - r)}) begin
                    if (bad < 3) $display("      file row %0d x %0d: %h, want %h", r, x,
                                          fileByte(HEADER_BYTES + r * W + x), pattern(x, H - 1 - r));
                    bad++;
                end
        check("pixels: bottom-up rows, left to right, top 2 bits 0", bad == 0);

        bad = 0;
        for (int b = FILE_BYTES; b < SECTORS * 512; b++) if (fileByte(b) !== 8'h00) bad++;
        check("padding after the file end is 0", bad == 0);
        check("nothing written before or after the file",
              card.findSector(FILE_LBA - 1) < 0 && card.findSector(FILE_LBA + SECTORS) < 0);

        // Optional: dump the file for a visual check (simulation only, off by default).
        if ($test$plusargs("dumpbmp")) begin
            int fd;
            fd = $fopen("saver_test.bmp", "wb");
            for (int b = 0; b < FILE_BYTES; b++) $fwrite(fd, "%c", fileByte(b));
            $fclose(fd);
            $display("      (wrote saver_test.bmp)");
        end

        // ---- 2. Card pulled out in the middle of a save ----
        doneCount = 0; failCount = 0;
        @(negedge clk); start = 1;
        @(negedge clk); start = 0;
        repeat (100_000) @(posedge clk);         // a few sectors in
        card.present = 0;
        waitSave();
        check("card removed mid-save: failed pulse, not done, not busy",
              failCount == 1 && doneCount == 0 && !busy);

        // ---- 3. Card back: the next save works ----
        card.present = 1;
        card.powerCycle();
        waitReady();
        doneCount = 0; failCount = 0;
        @(negedge clk); start = 1;
        @(negedge clk); start = 0;
        waitSave();
        check("after re-insert: save completes (85 blocks)",
              doneCount == 1 && card.blocksWritten == SECTORS);

        if (errors == 0) $display("ALL TESTS PASSED");
        else             $display("%0d TEST(S) FAILED", errors);
        $finish;
    end

endmodule
