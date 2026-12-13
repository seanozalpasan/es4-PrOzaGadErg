// Self-checking testbench for fat32_locator (MBR, boot sector, root directory scan).
// Chain: fat32_locator <-> sd_controller <-> sd_card_model.
// The card model gets an MBR and a FAT32 boot sector shaped like a 32 GB card
// formatted by macOS Disk Utility ("MS-DOS (FAT)", Master Boot Record):
//   partition 1 at sector 8192, type 0x0C, 512 B/sector, 64 sectors/cluster,
//   32 reserved sectors, 2 FATs of 7417 sectors, root directory at cluster 2.
//   -> dataStart = 8192 + 32 + 2 * 7417 = 23058 = root directory (cluster 2).
// The root directory looks like macOS left it (volume label, long-name entry,
// .fseventsd folder, deleted file) plus decoys, then DRAW01..DRAW16.BMP.
`timescale 1ns/1ps

module fat32_locator_tb;

    localparam int CLK_HZ   = 25_175_000;
    localparam int RETRY_US = 300;

    localparam logic [31:0] PART_START = 32'd8192;
    localparam logic [15:0] RESERVED   = 16'd32;
    localparam logic [31:0] FAT_SIZE   = 32'd7417;
    localparam logic [7:0]  SPC        = 8'd64;
    localparam logic [31:0] ROOT_CLUS  = 32'd2;
    localparam int          FILE_BYTES = 43_510;

    logic clk = 0;
    logic rst = 1;
    logic sdCs, sdSck, sdMosi, sdMiso;
    logic sdReady;
    logic [3:0] sdErr;
    logic rdStart, rdValid, rdDone;
    logic [31:0] rdLba;
    logic [7:0] rdData;
    logic fsReady;
    logic [3:0] fsErr;
    logic [31:0] dataStart, rootCluster;
    logic [7:0] secPerClus;
    logic [3:0] slotSel = 0;
    logic [31:0] slotLba;
    int errors = 0;

    sd_controller #(.CLK_HZ(CLK_HZ), .POWERUP_US(20), .ACMD41_TIMEOUT_US(3_000),
                    .READ_TIMEOUT_US(500), .RETRY_US(RETRY_US)) sd (
        .clk(clk), .rst(rst), .sdCs(sdCs), .sdSck(sdSck), .sdMosi(sdMosi),
        .sdMiso(sdMiso), .ready(sdReady), .errCode(sdErr),
        .rdStart(rdStart), .rdLba(rdLba), .rdData(rdData), .rdValid(rdValid), .rdDone(rdDone),
        // no writes in this test
        .wrStart(1'b0), .wrLba(32'd0), .wrData(8'd0), .wrValid(1'b0),
        /* verilator lint_off PINCONNECTEMPTY */
        .wrReq(), .wrDone());
        /* verilator lint_on PINCONNECTEMPTY */

    fat32_locator #(.CLK_HZ(CLK_HZ), .RETRY_US(RETRY_US)) dut (
        .clk(clk), .rst(rst), .sdReady(sdReady), .sdErr(sdErr),
        .rdStart(rdStart), .rdLba(rdLba), .rdData(rdData), .rdValid(rdValid), .rdDone(rdDone),
        .fsReady(fsReady), .fsErr(fsErr), .dataStart(dataStart),
        .secPerClus(secPerClus), .rootCluster(rootCluster),
        .slotSel(slotSel), .slotLba(slotLba));

    sd_card_model card (.cs(sdCs), .sck(sdSck), .mosi(sdMosi), .miso(sdMiso));

    always #19.86 clk = ~clk;

    task automatic check(input string name, input logic ok);
        if (ok) $display("PASS: %s", name);
        else begin
            $display("FAIL: %s", name);
            errors++;
        end
    endtask

    // ---------- building card contents ----------
    task automatic put16(input logic [31:0] lba, input int off, input logic [15:0] v);
        card.setByte(lba, off, v[7:0]);
        card.setByte(lba, off + 1, v[15:8]);
    endtask
    task automatic put32(input logic [31:0] lba, input int off, input logic [31:0] v);
        put16(lba, off, v[15:0]);
        put16(lba, off + 2, v[31:16]);
    endtask

    task automatic writeMbr(input logic [7:0] ptype, input logic [31:0] start, input bit goodSig);
        card.setByte(0, 446, 8'h00);         // partition 1: not bootable
        card.setByte(0, 'h1C2, ptype);
        put32(0, 'h1C6, start);
        put32(0, 'h1CA, 32'd60_000_000);     // partition size (not used)
        card.setByte(0, 510, goodSig ? 8'h55 : 8'h00);
        card.setByte(0, 511, goodSig ? 8'hAA : 8'h00);
    endtask

    task automatic writeBoot(input logic [31:0] lba, input logic [15:0] bps,
                             input logic [7:0] spc, input logic [7:0] nfats,
                             input logic [15:0] fat16size, input bit goodSig,
                             input logic [31:0] rootClus = ROOT_CLUS);
        card.setByte(lba, 0, 8'hEB); card.setByte(lba, 1, 8'h58); card.setByte(lba, 2, 8'h90);
        put16(lba, 'h0B, bps);
        card.setByte(lba, 'h0D, spc);
        put16(lba, 'h0E, RESERVED);
        card.setByte(lba, 'h10, nfats);
        put16(lba, 'h16, fat16size);
        put32(lba, 'h24, FAT_SIZE);
        put32(lba, 'h2C, rootClus);
        card.setByte(lba, 510, goodSig ? 8'h55 : 8'h00);
        card.setByte(lba, 511, goodSig ? 8'hAA : 8'h00);
    endtask

    // ---------- directory entries ----------
    // Entry number n of a directory that starts at sector `dirLba` (16 per sector).
    task automatic dirEntry(input logic [31:0] dirLba, input int n, input string name11,
                            input logic [7:0] attr, input logic [31:0] clus, input logic [31:0] size);
        logic [31:0] lba;
        int off;
        lba = dirLba + n / 16;
        off = (n % 16) * 32;
        for (int i = 0; i < 11; i++) card.setByte(lba, off + i, name11[i]);
        card.setByte(lba, off + 11, attr);
        put16(lba, off + 20, clus[31:16]);
        put16(lba, off + 26, clus[15:0]);
        put32(lba, off + 28, size);
    endtask

    // First cluster of DRAW(k+1).BMP in our test layouts (2 clusters each).
    function automatic logic [31:0] fileCluster(input int k);
        return 32'd10 + 32'(2 * k);
    endfunction

    // macOS-style junk + decoys from entry `first`, then the 16 files, then
    // the end marker. Returns the entry number after the end marker.
    task automatic writeRoot(input logic [31:0] dirLba, input int first,
                             input int skipFile = -1, input int badSizeFile = -1);
        int n;
        // (n is advanced on its own line: Icarus mishandles `n++` inside task arguments.)
        n = first;
        dirEntry(dirLba, n, "NO NAME    ", 8'h08, 0, 0); n++;            // volume label
        dirEntry(dirLba, n, "A.\000f\000s\000e\000", 8'h0F, 0, 32'hFFFF_FFFF); n++; // long-name part
        dirEntry(dirLba, n, ".fseventsd ", 8'h10, 3, 0); n++;            // folder
        dirEntry(dirLba, n, "\345RAW05  BMP", 8'h20, 40, FILE_BYTES); n++; // deleted (0xE5)
        dirEntry(dirLba, n, "DRAW02     ", 8'h10, 41, 0); n++;           // FOLDER named DRAW02
        dirEntry(dirLba, n, "DRAW00  BMP", 8'h20, 42, FILE_BYTES); n++;  // number 0: not a slot
        dirEntry(dirLba, n, "DRAW17  BMP", 8'h20, 44, FILE_BYTES); n++;  // number 17: not a slot
        dirEntry(dirLba, n, "DRAWAB  BMP", 8'h20, 46, FILE_BYTES); n++;  // not digits
        dirEntry(dirLba, n, "DRAW05  TXT", 8'h20, 48, FILE_BYTES); n++;  // wrong extension
        for (int k = 0; k < 16; k++) begin
            string nm;
            nm = $sformatf("DRAW%02d  BMP", k + 1);
            if (k == skipFile) continue;
            dirEntry(dirLba, n, nm, 8'h20, fileCluster(k),
                     (k == badSizeFile) ? 32'd43_000 : 32'(FILE_BYTES));
            n++;
        end
        n++;                                     // all zeros = end of directory
        dirEntry(dirLba, n, "DRAW03  BMP", 8'h20, 50, 32'd1);           // after the end: ignored
    endtask

    task automatic goodCard();
        card.clearSectors();
        writeMbr(8'h0C, PART_START, 1);
        writeBoot(PART_START, 16'd512, SPC, 8'd2, 16'd0, 1);
        writeRoot(32'd23058, 0);
    endtask

    // Every slot's LBA must be dataStart + (cluster - 2) * spc.
    task automatic checkTable(input string name, input logic [31:0] dStart, input int spc);
        int bad;
        bad = 0;
        for (int k = 0; k < 16; k++) begin
            @(negedge clk); slotSel = 4'(k);
            @(negedge clk); @(negedge clk);
            if (slotLba !== dStart + (fileCluster(k) - 32'd2) * 32'(spc)) begin
                $display("      slot %0d: LBA %0d, want %0d", k, slotLba,
                         dStart + (fileCluster(k) - 32'd2) * 32'(spc));
                bad++;
            end
        end
        check(name, bad == 0);
    endtask

    task automatic restart();
        card.powerCycle();
        rst = 1;
        repeat (4) @(posedge clk);
        rst = 0;
    endtask

    // Wait until fsReady, or fsErr == wantErr (if non-zero), or 30 ms.
    task automatic waitFs(input logic [3:0] wantErr);
        realtime t0;
        t0 = $realtime;
        while (($realtime - t0) < 30_000_000.0) begin
            @(posedge clk);
            if (wantErr == 0 && fsReady) break;
            if (wantErr != 0 && fsErr == wantErr) break;
        end
    endtask

    initial begin
        $dumpvars(0, fat32_locator_tb);

        // ---- 1. Good card ----
        goodCard();
        restart();
        #1;
        check("after rst: not ready, no error", !fsReady && fsErr == 0);
        waitFs(4'd0);
        check("good card: fsReady, no error", fsReady && fsErr == 0 && sdErr == 0);
        check($sformatf("good card: dataStart = %0d (want 23058)", dataStart), dataStart == 32'd23058);
        check($sformatf("good card: secPerClus = %0d (want 64)", secPerClus), secPerClus == SPC);
        check($sformatf("good card: rootCluster = %0d (want 2)", rootCluster), rootCluster == ROOT_CLUS);
        check("good card: 4 reads (MBR, boot, 2 directory sectors), stopped at the end marker",
              card.cmdCount[17] == 4 && card.lastReadLba == 32'd23059);
        checkTable("good card: all 16 slot LBAs = dataStart + (cluster-2)*64", 32'd23058, 64);
        repeat (50_000) @(posedge clk);
        check("good card: stays ready, no more reads", fsReady && card.cmdCount[17] == 4);

        // ---- 2. One FAT (numFATs = 1) ----
        card.clearSectors();
        writeMbr(8'h0B, PART_START, 1);        // type 0x0B (FAT32 CHS) also accepted
        writeBoot(PART_START, 16'd512, SPC, 8'd1, 16'd0, 1);
        writeRoot(32'd15641, 0);
        restart();
        waitFs(4'd0);
        check($sformatf("1 FAT, type 0x0B: dataStart = %0d (want 15641)", dataStart),
              fsReady && dataStart == 32'd15641);

        // ---- 3. MBR problems -> error 6 ----
        card.clearSectors();
        writeMbr(8'h0C, PART_START, 0);        // no 0x55AA
        restart();
        waitFs(4'd6);
        check("MBR without 0x55AA: fsErr 6, not ready", fsErr == 4'd6 && !fsReady);

        card.clearSectors();
        writeMbr(8'h07, PART_START, 1);        // exFAT/NTFS partition
        restart();
        waitFs(4'd6);
        check("exFAT partition (type 0x07): fsErr 6", fsErr == 4'd6 && !fsReady);

        card.clearSectors();
        writeMbr(8'hEE, 32'd1, 1);             // protective MBR = GPT disk
        restart();
        waitFs(4'd6);
        check("GPT card (type 0xEE): fsErr 6", fsErr == 4'd6 && !fsReady);

        // ---- 4. Boot-sector problems -> error 7 ----
        card.clearSectors();
        writeMbr(8'h0C, PART_START, 1);
        writeBoot(PART_START, 16'd4096, SPC, 8'd2, 16'd0, 1);
        restart();
        waitFs(4'd7);
        check("4096 bytes/sector: fsErr 7", fsErr == 4'd7 && !fsReady);

        card.clearSectors();
        writeMbr(8'h0C, PART_START, 1);
        writeBoot(PART_START, 16'd512, SPC, 8'd2, 16'd200, 1);
        restart();
        waitFs(4'd7);
        check("FAT16 boot sector (16-bit FAT size != 0): fsErr 7", fsErr == 4'd7);

        card.clearSectors();
        writeMbr(8'h0C, PART_START, 1);
        writeBoot(PART_START, 16'd512, 8'd48, 8'd2, 16'd0, 1);
        restart();
        waitFs(4'd7);
        check("48 sectors/cluster (not a power of 2): fsErr 7", fsErr == 4'd7);

        card.clearSectors();
        writeMbr(8'h0C, PART_START, 1);
        writeBoot(PART_START, 16'd512, SPC, 8'd2, 16'd0, 0);
        restart();
        waitFs(4'd7);
        check("boot sector without 0x55AA: fsErr 7", fsErr == 4'd7);

        // ---- 5. Fix the card during the retry pause -> recovers ----
        goodCard();
        waitFs(4'd0);
        check("card fixed while in fs error: retry succeeds", fsReady && fsErr == 0
              && dataStart == 32'd23058);

        // ---- 6. Read error while reading the boot sector ----
        // Make every read fail, restart, then heal the card once sd reports error 5.
        card.readErrorToken = 1;
        restart();
        begin
            realtime t0;
            t0 = $realtime;
            while (sdErr != 4'd5 && ($realtime - t0) < 30_000_000.0) @(posedge clk);
        end
        check("read error: sdErr 5, not fsReady", sdErr == 4'd5 && !fsReady);
        card.readErrorToken = 0;
        waitFs(4'd0);
        check("read error healed: card re-inits, locator starts over, fsReady",
              fsReady && sdErr == 0 && dataStart == 32'd23058);

        // ---- 7. Directory problems ----
        card.clearSectors();
        writeMbr(8'h0C, PART_START, 1);
        writeBoot(PART_START, 16'd512, SPC, 8'd2, 16'd0, 1);
        writeRoot(32'd23058, 0, 6);            // DRAW07 missing
        restart();
        waitFs(4'd8);
        check("DRAW07.BMP missing: fsErr 8, not ready", fsErr == 4'd8 && !fsReady);

        card.clearSectors();
        writeMbr(8'h0C, PART_START, 1);
        writeBoot(PART_START, 16'd512, SPC, 8'd2, 16'd0, 1);
        writeRoot(32'd23058, 0, -1, 2);        // DRAW03 has the wrong size
        restart();
        waitFs(4'd9);
        check("DRAW03.BMP wrong size: fsErr 9, not ready", fsErr == 4'd9 && !fsReady);

        card.clearSectors();                    // freshly formatted: only a label
        writeMbr(8'h0C, PART_START, 1);
        writeBoot(PART_START, 16'd512, SPC, 8'd2, 16'd0, 1);
        dirEntry(32'd23058, 0, "NO NAME    ", 8'h08, 0, 0);
        restart();
        waitFs(4'd8);
        check("unprepared card (empty root): fsErr 8", fsErr == 4'd8);
        check("unprepared card: read just 1 directory sector", card.cmdCount[17] >= 3
              && card.lastReadLba == 32'd23058);

        // ---- 8. 8 sectors/cluster, root at cluster 5, files start in the 4th sector ----
        // rootLba = 23058 + (5 - 2) * 8 = 23082. 50 long-name entries push the
        // files into directory sectors 3 and 4.
        card.clearSectors();
        writeMbr(8'h0C, PART_START, 1);
        writeBoot(PART_START, 16'd512, 8'd8, 8'd2, 16'd0, 1, 32'd5);
        for (int n = 0; n < 50; n++) dirEntry(32'd23082, n, "Bxxxxxxxxxx", 8'h0F, 0, 0);
        writeRoot(32'd23082, 50);
        restart();
        waitFs(4'd0);
        check("8 sectors/cluster, root cluster 5: fsReady", fsReady && fsErr == 0);
        checkTable("8 sectors/cluster: all 16 slot LBAs = dataStart + (cluster-2)*8", 32'd23058, 8);

        // ---- 9. Scan stops at the end of the root's first cluster ----
        // 2 sectors/cluster; 32 junk entries fill both sectors, the files would
        // only come in a 3rd sector (another cluster), which we don't read.
        card.clearSectors();
        writeMbr(8'h0C, PART_START, 1);
        writeBoot(PART_START, 16'd512, 8'd2, 8'd2, 16'd0, 1);
        for (int n = 0; n < 32; n++) dirEntry(32'd23058, n, "Bxxxxxxxxxx", 8'h0F, 0, 0);
        writeRoot(32'd23058, 32);
        restart();
        waitFs(4'd8);
        check("root bigger than 1 cluster: reads only that cluster, fsErr 8",
              fsErr == 4'd8 && card.lastReadLba == 32'd23059);

        if (errors == 0) $display("ALL TESTS PASSED");
        else             $display("%0d TEST(S) FAILED", errors);
        $finish;
    end

endmodule
