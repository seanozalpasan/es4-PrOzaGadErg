// Self-checking testbench for sd_controller (step 2: initialization).
// Talks to sd_card_model (behavioral SD card). A full init is ~117 bytes at
// 393 kHz (20 us per byte), about 2.4 ms of simulated time.
// parameters so a whole retry cycle takes a few ms of simulated time:
//   POWERUP_US 20, ACMD41 timeout 3 ms, read timeout 0.5 ms, RETRY_US 300.
// The real clock rate is kept (25.175 MHz) so the init SCK speed is the real one.
`timescale 1ns/1ps

module sd_controller_tb;

    localparam int CLK_HZ     = 25_175_000;
    localparam int TIMEOUT_US = 3_000;
    localparam int RETRY_US   = 300;
    localparam int READ_TIMEOUT_US = 500;
    localparam int WRITE_TIMEOUT_US = 500;

    logic clk = 0;
    logic rst = 1;
    logic sdCs, sdSck, sdMosi, sdMiso;
    logic ready;
    logic [3:0] errCode;
    logic rdStart = 0;
    logic [31:0] rdLba = 0;
    logic [7:0] rdData;
    logic rdValid, rdDone;
    logic wrStart = 0;
    logic [31:0] wrLba = 0;
    logic wrReq, wrValid = 0, wrDone;
    logic [7:0] wrData = 0;
    int   errors = 0;

    sd_controller #(
        .CLK_HZ(CLK_HZ), .POWERUP_US(20),
        .ACMD41_TIMEOUT_US(TIMEOUT_US), .READ_TIMEOUT_US(READ_TIMEOUT_US),
        .WRITE_TIMEOUT_US(WRITE_TIMEOUT_US),
        .RETRY_US(RETRY_US)
    ) dut (
        .clk(clk), .rst(rst), .sdCs(sdCs), .sdSck(sdSck), .sdMosi(sdMosi),
        .sdMiso(sdMiso), .ready(ready), .errCode(errCode),
        .rdStart(rdStart), .rdLba(rdLba), .rdData(rdData), .rdValid(rdValid), .rdDone(rdDone),
        .wrStart(wrStart), .wrLba(wrLba), .wrReq(wrReq), .wrData(wrData),
        .wrValid(wrValid), .wrDone(wrDone));

    sd_card_model card (.cs(sdCs), .sck(sdSck), .mosi(sdMosi), .miso(sdMiso));

    always #19.86 clk = ~clk;   // 25.175 MHz

    task automatic check(input string name, input logic ok);
        if (ok) $display("PASS: %s", name);
        else begin
            $display("FAIL: %s", name);
            errors++;
        end
    endtask

    // Restart both sides: reset the controller and "re-insert" the card.
    task automatic restart();
        card.powerCycle();
        rst = 1;
        repeat (4) @(posedge clk);
        rst = 0;
    endtask

    // Wait until ready, or errCode == wantErr (if non-zero), or maxUs passes.
    // Returns the elapsed time in us.
    task automatic waitResult(input logic [3:0] wantErr, input int maxUs, output real us);
        realtime t0;
        t0 = $realtime;
        while (($realtime - t0) < maxUs * 1000.0) begin
            @(posedge clk);
            if (wantErr == 0 && ready) break;
            if (wantErr != 0 && errCode == wantErr) break;
        end
        us = ($realtime - t0) / 1000.0;
    endtask

    // Collect every byte the controller streams out during a read.
    logic [7:0] got [0:1023];
    int gotCount = 0, doneCount = 0;
    always @(posedge clk) begin
        if (rdValid) begin
            if (gotCount < 1024) got[gotCount] = rdData;
            gotCount++;
        end
        if (rdDone) doneCount++;
    end

    // Byte source for writes: answers each wrReq after 1..6 clocks (varying,
    // like the canvas will) with pattern(wrSeed, n) for the n-th request.
    logic [31:0] wrSeed = 0;
    int wrReqCount = 0, wrDoneCount = 0;
    always @(posedge clk) if (wrDone) wrDoneCount++;
    initial begin
        forever begin
            @(posedge clk);
            if (wrReq) begin
                int n;
                n = wrReqCount;
                wrReqCount++;
                repeat (1 + n % 6) @(posedge clk);
                #1 wrData = pattern(wrSeed, n % 512); wrValid = 1;
                @(posedge clk);
                #1 wrValid = 0;
            end
        end
    end

    // Write one block whose bytes are pattern(lba, i); wait for wrDone or an error.
    task automatic writeBlock(input logic [31:0] lba, output logic ok);
        realtime t0;
        wrReqCount = 0;
        wrDoneCount = 0;
        wrSeed = lba;
        @(negedge clk);
        wrLba = lba;
        wrStart = 1;
        @(negedge clk);
        wrStart = 0;
        t0 = $realtime;
        while (($realtime - t0) < 5_000_000.0 && wrDoneCount == 0 && errCode == 0)
            @(posedge clk);
        @(posedge clk);
        ok = (wrDoneCount == 1);
    endtask

    // The card holds pattern(lba, i) in sector lba.
    function automatic logic cardHasPattern(input logic [31:0] lba);
        for (int i = 0; i < 512; i++)
            if (card.getByte(lba, i) !== pattern(lba, i)) return 0;
        return 1;
    endfunction

    // Expected content of a test sector: depends on the LBA and the offset.
    function automatic logic [7:0] pattern(input logic [31:0] lba, input int i);
        return 8'(i * 7 + (i >> 8) + lba[7:0] * 13 + 1);
    endfunction

    task automatic fillSector(input logic [31:0] lba);
        for (int i = 0; i < 512; i++) card.setByte(lba, i, pattern(lba, i));
    endtask

    // Ask for one block; wait for rdDone or an error (max 5 ms).
    task automatic readBlock(input logic [31:0] lba, output logic ok);
        realtime t0;
        gotCount = 0;
        doneCount = 0;
        @(negedge clk);
        rdLba = lba;
        rdStart = 1;
        @(negedge clk);
        rdStart = 0;
        t0 = $realtime;
        while (($realtime - t0) < 5_000_000.0 && doneCount == 0 && errCode == 0)
            @(posedge clk);
        @(posedge clk);     // let the counters catch the last pulse
        ok = (doneCount == 1);
    endtask

    // 512 bytes received and all equal to the pattern of `lba`.
    function automatic logic blockMatches(input logic [31:0] lba);
        if (gotCount != 512) return 0;
        for (int i = 0; i < 512; i++)
            if (got[i] !== pattern(lba, i)) return 0;
        return 1;
    endfunction

    initial begin
        real us;
        logic ok;

        $dumpvars(0, sd_controller_tb);

        // ---- 1. Normal SDHC card, busy for 3 ACMD41 rounds ----
        card.acmd41BusyRounds = 3;
        restart();
        #1;
        check("right after rst: CS high, not ready, no error",
              sdCs == 1 && !ready && errCode == 0);
        waitResult(4'd0, 10_000, us);
        $display("      (init took %0.0f us)", us);
        check("normal card: ready, errCode 0", ready && errCode == 0);
        check($sformatf("normal card: %0d clocks with CS high before CMD0 (need >= 74)",
                        card.highClocksBeforeCmd0), card.highClocksBeforeCmd0 >= 74);
        check($sformatf("normal card: init SCK period %0.0f ns (need >= 2500 = 400 kHz)",
                        card.minInitPeriodNs), card.minInitPeriodNs >= 2500.0);
        check("normal card: CMD0, CMD8, CMD58 sent once each",
              card.cmdCount[0] == 1 && card.cmdCount[8] == 1 && card.cmdCount[58] == 1);
        check("normal card: ACMD41 sent 4 times (3 busy + 1 ready), each after CMD55",
              card.cmdCount[41] == 4 && card.cmdCount[55] == 4);
        check("normal card: ACMD41 had the HCS bit (SDHC support)", card.hcsSeen);
        check("normal card: no CRC errors (CMD0 0x95, CMD8 0x87)", card.crcErrors == 0);
        check("normal card: fast SCK after init (halfPeriod 2)", dut.halfPeriod == 6'd2);
        check("normal card: CS high (idle) once ready", sdCs == 1);
        repeat (20_000) @(posedge clk);
        check("normal card: stays ready (no retries)", ready && card.cmdCount[0] == 1);

        // ---- 2. No card, then the card is inserted (hot-plug recovery) ----
        card.present = 0;
        restart();
        waitResult(4'd1, 10_000, us);
        check("no card: errCode 1 (CMD0 no answer), not ready", errCode == 4'd1 && !ready);
        check("no card: CS high while waiting to retry", sdCs == 1);
        card.present = 1;           // insert the card during the retry pause
        card.powerCycle();
        waitResult(4'd0, RETRY_US + 10_000, us);
        $display("      (recovered %0.0f us after insertion)", us);
        check("card inserted later: retry succeeds, ready, errCode cleared",
              ready && errCode == 0);

        // ---- 3. Old v1 card: CMD8 is an illegal command ----
        card.v1Card = 1;
        restart();
        waitResult(4'd2, 10_000, us);
        check("v1 card: errCode 2 (CMD8), not ready", errCode == 4'd2 && !ready);
        card.v1Card = 0;

        // ---- 4. Card never finishes power-up: ACMD41 timeout ----
        card.acmd41BusyRounds = 1_000_000;
        restart();
        waitResult(4'd3, TIMEOUT_US + 10_000, us);
        $display("      (gave up after %0.0f us; timeout is %0d us)", us, TIMEOUT_US);
        check("stuck card: errCode 3 (ACMD41), not ready", errCode == 4'd3 && !ready);
        check("stuck card: waited the full timeout before giving up", us >= TIMEOUT_US);
        card.acmd41BusyRounds = 3;

        // ---- 5. Standard-capacity card (CCS = 0): byte addressing, rejected ----
        card.sdhc = 0;
        restart();
        waitResult(4'd4, 10_000, us);
        check("SDSC card: errCode 4 (CMD58 / not SDHC), not ready", errCode == 4'd4 && !ready);
        card.sdhc = 1;

        // ---- 6. A good card again after all that ----
        restart();
        waitResult(4'd0, 10_000, us);
        check("good card after errors: ready", ready && errCode == 0);

        // ---- 7. Block reads (CMD17) ----
        fillSector(32'd0);
        fillSector(32'd8192);
        fillSector(32'h01D1_C0DE);          // a large LBA: checks all 32 argument bits
        readBlock(32'd0, ok);
        check("read sector 0: rdDone once, 512 bytes, all correct",
              ok && blockMatches(32'd0));
        check("read sector 0: CMD17 argument = LBA (block addressing)",
              card.lastReadLba == 32'd0 && card.cmdCount[17] == 1);
        #1;
        check("read sector 0: ready again, CS high, no error", ready && sdCs && errCode == 0);
        readBlock(32'h01D1_C0DE, ok);
        check("read sector 0x01D1C0DE: correct data, argument passed through",
              ok && blockMatches(32'h01D1_C0DE) && card.lastReadLba == 32'h01D1_C0DE);
        card.readDelayBytes = 40;           // slow card: many 0xFF before the token
        readBlock(32'd8192, ok);
        check("read with a long wait for the token: correct data", ok && blockMatches(32'd8192));
        card.readDelayBytes = 3;
        readBlock(32'd5, ok);
        check("read of an empty sector: 512 zeros", ok && gotCount == 512 && got[0] == 0 && got[511] == 0);

        // Error token -> error 5, not ready, then recovery through re-init.
        card.readErrorToken = 1;
        readBlock(32'd0, ok);
        check("error token: no rdDone, errCode 5, not ready", !ok && errCode == 4'd5 && !ready);
        check("error token: no data bytes delivered", gotCount == 0);
        card.readErrorToken = 0;
        waitResult(4'd0, RETRY_US + 10_000, us);
        check("after a read error: re-init, ready again, errCode cleared", ready && errCode == 0);
        readBlock(32'd0, ok);
        check("after recovery: read works again", ok && blockMatches(32'd0));

        // No token at all -> timeout -> error 5.
        card.readNoToken = 1;
        readBlock(32'd0, ok);
        check("no data token: times out with errCode 5", !ok && errCode == 4'd5);
        card.readNoToken = 0;

        // Card pulled out while ready: the next read fails, the retry finds no card.
        waitResult(4'd0, RETRY_US + 10_000, us);
        card.present = 0;
        readBlock(32'd0, ok);
        check("card removed: read fails with errCode 5", !ok && errCode == 4'd5);
        waitResult(4'd1, RETRY_US + 10_000, us);
        check("card removed: retry reports no card (errCode 1)", errCode == 4'd1 && !ready);
        card.present = 1;
        card.powerCycle();
        waitResult(4'd0, RETRY_US + 10_000, us);
        readBlock(32'd8192, ok);
        check("card re-inserted: ready and reads work", ok && blockMatches(32'd8192));

        // ---- 8. Block writes (CMD24) ----
        readBlock(32'd0, ok);                   // make sure we're ready
        writeBlock(32'd34928, ok);
        check("write: wrDone once, card stored the block", ok && card.blocksWritten == 1);
        check("write: exactly 512 byte requests", wrReqCount == 512);
        check("write: card holds exactly the bytes sent", cardHasPattern(32'd34928));
        check("write: CMD24 argument = LBA", card.lastWriteLba == 32'd34928);
        #1;
        check("write: ready again, CS high, no error", ready && sdCs && errCode == 0);
        readBlock(32'd34928, ok);
        check("write then read back: same data", ok && blockMatches(32'd34928));
        card.writeBusyBytes = 300;              // slow flash: long busy time
        writeBlock(32'd34929, ok);
        check("write with a long busy time: ok", ok && cardHasPattern(32'd34929));
        card.writeBusyBytes = 20;

        card.writeReject = 1;                   // card says "write error"
        writeBlock(32'd34930, ok);
        check("rejected write: no wrDone, errCode 10, not ready", !ok && errCode == 4'd10 && !ready);
        check("rejected write: nothing stored", card.getByte(32'd34930, 0) == 8'h00);
        card.writeReject = 0;
        waitResult(4'd0, RETRY_US + 10_000, us);
        check("after a write error: re-init, ready", ready && errCode == 0);

        card.writeStuckBusy = 1;                // never finishes programming
        writeBlock(32'd34931, ok);
        check("card stuck busy: times out with errCode 10", !ok && errCode == 4'd10);
        card.writeStuckBusy = 0;
        waitResult(4'd0, RETRY_US + 10_000, us);
        writeBlock(32'd34932, ok);
        check("after recovery: writes work again", ok && cardHasPattern(32'd34932));

        if (errors == 0) $display("ALL TESTS PASSED");
        else             $display("%0d TEST(S) FAILED", errors);
        $finish;
    end

endmodule
