/*
//---------------------------------------------
// File:    
// Author:  
// Description: 
//---------------------------------------------
*/

// Finds the save files on the SD card's FAT32 filesystem, read-only.
//   Step 3: MBR + FAT32 boot sector -> filesystem geometry.
//   Step 4: scan the root directory for DRAW01.BMP .. DRAW16.BMP and store
//           the first sector (LBA) of each one in a 16-entry table.
// The FPGA never changes the FAT or the directory; later it only overwrites
// the files' contents, so the laptop sees the new pictures.
//
// No sector buffer is needed: sd_controller streams each block one byte at a
// time, and the fields we need are picked out by their byte offset on the fly.
//
// 1. Sector 0 = MBR (Master Boot Record):
//      0x1C2      partition 1 type: 0x0B or 0x0C = FAT32 (macOS "MS-DOS (FAT)")
//      0x1C6..9   partition 1 start sector (little-endian, 32 bit)
//      510, 511   signature 0x55 0xAA
// 2. Partition start sector = FAT32 boot sector (BPB):
//      0x0B..C    bytes per sector, must be 512
//      0x0D       sectors per cluster (power of 2)
//      0x0E..F    reserved sectors (the FATs start after these)
//      0x10       number of FATs (1 or 2)
//      0x16..17   16-bit FAT size, 0 on FAT32 (non-zero means FAT12/16)
//      0x24..27   FAT size in sectors (32 bit)
//      0x2C..2F   root directory's first cluster
//      510, 511   signature 0x55 0xAA
// 3. dataStart = partStart + reserved + numFATs * fatSize: the sector of
//    cluster 2, so cluster c starts at  dataStart + (c - 2) * secPerClus.
// 4. Root directory (its first cluster only: secPerClus sectors, 16 entries
//    of 32 bytes per sector; enough for a freshly prepared card):
//      byte 0      0x00 = end of directory (stop), 0xE5 = deleted entry
//      bytes 0..10 8.3 name, space padded: "DRAW01  BMP"
//      byte 11     attributes: 0x08 volume label / 0x0F long-name part /
//                  0x10 directory -> never a match
//      20..21      first cluster, high 16 bits
//      26..27      first cluster, low 16 bits
//      28..31      file size in bytes, must be FILE_BYTES
//    Long names, macOS "._" files and folders simply don't match the 8.3 name.
//    tools/sd_prepare.py writes the 16 files in order onto a freshly
//    formatted card, so each file is contiguous: sector k of a file is at
//    its start LBA + k.
//
// Errors (fsErr, shown as LED blink counts after sd_controller's 1-5):
//   6 = MBR wrong: no 0x55AA, or partition 1 is not FAT32 (e.g. exFAT / GPT)
//   7 = boot sector wrong: no 0x55AA, not 512 bytes/sector, not FAT32, bad values
//   8 = not all 16 DRAWxx.BMP files found (card not prepared)
//   9 = a DRAWxx.BMP file has the wrong size (or no clusters)
// A filesystem error is retried every RETRY_US (in case the card was swapped).
//
// Size (the iCE40 is nearly full): fields that are only compared with fixed
// values (signature, partition type, bytes/sector, FAT16 size, FAT count,
// file size) are checked byte by byte as they arrive, into one "still ok"
// flag, instead of being stored and compared whole. The sums share ONE 32-bit
// adder, the two "(cluster - 2) * secPerClus" share one subtractor and a
// one-bit-per-clock shifter, and the directory read address just counts up.
// If the card itself fails (sdErr != 0), it waits for the card to be ready
// again and starts over.

module fat32_locator #(
    parameter int CLK_HZ     = 25_175_000,
    parameter int RETRY_US   = 1_000_000,
    parameter int NUM_SLOTS  = 16,          // DRAW01 .. DRAW16
    parameter int FILE_BYTES = 43_510       // 240x180 8-bit BMP (see sd_prepare.py)
) (
    input  logic        clk,
    input  logic        rst,

    // to/from sd_controller
    input  logic        sdReady,
    input  logic [3:0]  sdErr,
    output logic        rdStart,
    output logic [31:0] rdLba,
    input  logic [7:0]  rdData,
    input  logic        rdValid,
    input  logic        rdDone,

    // results
    output logic        fsReady,      // all files found: the table below is valid
    output logic [3:0]  fsErr,        // 0 = no filesystem error
    output logic [31:0] dataStart,    // first sector of cluster 2
    output logic [7:0]  secPerClus,
    output logic [31:0] rootCluster,

    // slot table lookup: slotLba = first sector of DRAW(slotSel+1).BMP,
    // one clock after slotSel (registered read)
    input  logic [3:0]  slotSel,
    output logic [31:0] slotLba
);

    localparam logic [3:0] ERR_NONE    = 4'd0;
    localparam logic [3:0] ERR_MBR     = 4'd6;
    localparam logic [3:0] ERR_BOOT    = 4'd7;
    localparam logic [3:0] ERR_MISSING = 4'd8;
    localparam logic [3:0] ERR_SIZE    = 4'd9;

    localparam int RETRY_CLKS  = (CLK_HZ / 1_000_000) * RETRY_US;
    localparam int TIMER_WIDTH = $clog2(RETRY_CLKS + 1);

    localparam logic [NUM_SLOTS-1:0] ALL_FOUND = '1;

    typedef enum logic [4:0] {
        S_WAIT_CARD,   // wait for sd_controller to be ready
        S_MBR_REQ,     // ask for sector 0
        S_MBR_READ,    // collect MBR fields
        S_MBR_CHECK,
        S_BOOT_REQ,    // ask for the partition's first sector
        S_BOOT_READ,   // collect boot-sector fields
        S_BOOT_CHECK,
        S_CALC_FAT,    // dataStart = partStart + reserved
        S_CALC_DATA1,  //           + fatSize
        S_CALC_DATA2,  //           + fatSize again if there are 2 FATs
        S_CALC_ROOT1,  // clusOffset = (rootCluster - 2), then shifted
        S_CALC_ROOT2,  // rdLba = dataStart + clusOffset (root directory start)
        S_DIR_REQ,     // ask for root directory sector dirSector
        S_DIR_READ,    // match entries on the fly
        S_DIR_NEXT,    // next directory sector, or finish
        S_DIR_CHECK,   // all files found?
        S_DONE,        // table valid
        S_FS_ERROR     // wait RETRY_US, then try again
    } state_t;

    state_t state;

    logic [8:0]  offset;      // byte offset of the next rdValid byte in the sector
    logic [4:0]  entryByte;   // offset within the current 32-byte directory entry
    assign entryByte = offset[4:0];

    // Fixed-value checks of the MBR / boot sector, done byte by byte as the
    // bytes arrive (set at each sector request, cleared by any wrong byte):
    //   MBR : type 0x0B/0x0C, signature 0x55AA
    //   boot: 512 bytes/sector, 16-bit FAT size 0, 1 or 2 FATs, signature
    logic        fieldsOk;
    // MBR: the partition start goes straight into dataStart (the sum starts there).
    // Boot-sector fields that are really used:
    logic [15:0] reserved;
    logic        twoFats;      // number of FATs is 2 (1 or 2 is checked)
    logic [31:0] fatSize;

    // Root directory scan
    logic [31:0] clusOffset;   // (cluster - 2) * secPerClus, shared by the calcs
    logic [2:0]  shiftLeft;    // shifts of clusOffset still to do (x2 each)
    logic [7:0]  dirSector;    // which sector of the root cluster we're reading
    logic        endSeen;      // an end-of-directory entry was seen

    // Current directory entry, collected byte by byte
    logic        nameOk;       // name bytes so far match "DRAW??  BMP", attr ok
    logic [3:0]  tens, ones;   // the two digits
    logic [15:0] clusHi, clusLo;
    logic        sizeOk;       // file size bytes so far match FILE_BYTES
    logic        entryEnd;     // pulse: the last byte of an entry was just collected

    // A matched entry: clusOffset = cluster - 2, shifted secPerClus times
    // (one bit per clock), then table[slot] = dataStart + clusOffset.
    logic        hitPending;
    logic [3:0]  hitSlot;
    logic        tableWe;

    logic [NUM_SLOTS-1:0] foundMask;
    logic                 sizeBad;

    logic [TIMER_WIDTH-1:0] timer;

    // Little-endian multi-byte fields: each new byte goes in at the top and
    // shifts the earlier (lower) bytes down, so after the last byte the value
    // is in place. `kept` is the field without its lowest byte (that byte drops out).
    function automatic logic [31:0] le32(input logic [23:0] kept, input logic [7:0] b);
        le32 = {b, kept};
    endfunction
    function automatic logic [15:0] le16(input logic [7:0] kept, input logic [7:0] b);
        le16 = {b, kept};
    endfunction

    // secPerClus is a power of 2 (checked), so "* secPerClus" is a shift.
    logic [2:0] spcShift;
    always_comb begin
        case (secPerClus)
            8'd2:    spcShift = 3'd1;
            8'd4:    spcShift = 3'd2;
            8'd8:    spcShift = 3'd3;
            8'd16:   spcShift = 3'd4;
            8'd32:   spcShift = 3'd5;
            8'd64:   spcShift = 3'd6;
            8'd128:  spcShift = 3'd7;
            default: spcShift = 3'd0;   // 1
        endcase
    end

    // ---------------- shared arithmetic ----------------
    // One 32-bit adder for every sum; the state picks what gets added:
    //   S_CALC_FAT    dataStart (= partition start) + reserved
    //   S_CALC_DATA*  dataStart + fatSize
    //   otherwise     dataStart + clusOffset (root directory, file table)
    logic [31:0] addB, addSum;
    always_comb begin
        case (state)
            S_CALC_FAT:                 addB = {16'd0, reserved};
            S_CALC_DATA1, S_CALC_DATA2: addB = fatSize;
            default:                    addB = clusOffset;
        endcase
    end
    assign addSum = dataStart + addB;

    // One subtractor for "cluster - 2": the root's cluster in S_CALC_ROOT1,
    // else the directory entry's cluster.
    logic [31:0] clusMinus2;
    assign clusMinus2 = ((state == S_CALC_ROOT1) ? rootCluster : {clusHi, clusLo}) - 32'd2;

    // The table is written once the shifting of a hit's clusOffset is done.
    assign tableWe = hitPending && (shiftLeft == 3'd0);

    // Byte k (0 = lowest) of FILE_BYTES, to check the size field byte by byte.
    function automatic logic [7:0] fileBytesByte(input logic [1:0] k);
        fileBytesByte = 8'((32'(FILE_BYTES)) >> {k, 3'b000});
    endfunction

    // Name byte i of "DRAW??  BMP" (? = digit, checked separately).
    function automatic logic nameByteOk(input logic [4:0] i, input logic [7:0] b);
        case (i)
            5'd0:       nameByteOk = (b == "D");
            5'd1:       nameByteOk = (b == "R");
            5'd2:       nameByteOk = (b == "A");
            5'd3:       nameByteOk = (b == "W");
            5'd4, 5'd5: nameByteOk = (b >= "0" && b <= "9");
            5'd6, 5'd7: nameByteOk = (b == " ");
            5'd8:       nameByteOk = (b == "B");
            5'd9:       nameByteOk = (b == "M");
            5'd10:      nameByteOk = (b == "P");
            default:    nameByteOk = ((b & 8'h18) == 8'h00);   // 11: not label/LFN/dir
        endcase
    endfunction

    // File number from the two digits: 1..16 is valid -> slot 0..15.
    logic [4:0] fileNum;
    logic       fileNumOk;
    always_comb begin
        fileNum   = 5'(tens) * 5'd10 + 5'(ones);   // tens <= 1 is checked below
        fileNumOk = (tens <= 4'd1) && (fileNum >= 5'd1) && (fileNum <= 5'(NUM_SLOTS));
    end

    // Checks on the collected fields.
    logic mbrOk, bootOk;
    always_comb begin
        // fieldsOk covers signature, partition type (MBR) and bytes/sector,
        // FAT count, 16-bit FAT size = 0 i.e. FAT32 (boot sector).
        mbrOk  = fieldsOk
              && (dataStart != 32'd0);                          // partition start
        bootOk = fieldsOk
              && (secPerClus != 8'd0)
              && ((secPerClus & (secPerClus - 8'd1)) == 8'd0)   // power of 2
              && (fatSize != 32'd0)
              && (rootCluster >= 32'd2);
    end

    // ---------------- slot table: 16 x 32-bit LBAs ----------------
    // Kept in its own block with no reset and a registered read, so it can
    // become block RAM instead of 512 flip-flops.
    logic [31:0] lbaTable [0:NUM_SLOTS-1];
    always_ff @(posedge clk) begin
        if (tableWe) lbaTable[hitSlot] <= addSum;     // dataStart + clusOffset
        slotLba <= lbaTable[slotSel];
    end

    assign fsReady = (state == S_DONE);

    always_ff @(posedge clk) begin
        if (rst) begin
            state       <= S_WAIT_CARD;
            rdStart     <= 1'b0;
            rdLba       <= '0;
            fsErr       <= ERR_NONE;
            offset      <= '0;
            fieldsOk    <= 1'b0;
            secPerClus  <= '0;
            reserved    <= '0;
            twoFats     <= 1'b0;
            fatSize     <= '0;
            rootCluster <= '0;
            dataStart   <= '0;
            clusOffset  <= '0;
            shiftLeft   <= '0;
            dirSector   <= '0;
            endSeen     <= 1'b0;
            nameOk      <= 1'b0;
            tens        <= '0;
            ones        <= '0;
            clusHi      <= '0;
            clusLo      <= '0;
            sizeOk      <= 1'b0;
            entryEnd    <= 1'b0;
            hitPending  <= 1'b0;
            hitSlot     <= '0;
            foundMask   <= '0;
            sizeBad     <= 1'b0;
            timer       <= '0;
        end else begin
            rdStart   <= 1'b0;
            entryEnd  <= 1'b0;
            if (timer != '1) timer <= timer + 1'b1;

            // ---- collect fields from the byte stream ----
            if (rdValid) begin
                offset <= offset + 9'd1;
                if (state == S_MBR_READ) begin
                    if ((offset == 9'h1C2 && rdData != 8'h0B && rdData != 8'h0C) ||   // not FAT32
                        (offset == 9'd510 && rdData != 8'h55) ||                     // signature
                        (offset == 9'd511 && rdData != 8'hAA))
                        fieldsOk <= 1'b0;
                    if (offset >= 9'h1C6 && offset <= 9'h1C9) dataStart <= le32(dataStart[31:8], rdData);
                end
                if (state == S_BOOT_READ) begin
                    if ((offset == 9'h00B && rdData != 8'h00) ||                     // 512 =
                        (offset == 9'h00C && rdData != 8'h02) ||                     //   0x0200
                        (offset == 9'h010 && rdData != 8'd1 && rdData != 8'd2) ||    // 1 or 2 FATs
                        (offset == 9'h016 && rdData != 8'h00) ||                     // FAT32: 16-bit
                        (offset == 9'h017 && rdData != 8'h00) ||                     //   FAT size 0
                        (offset == 9'd510 && rdData != 8'h55) ||                     // signature
                        (offset == 9'd511 && rdData != 8'hAA))
                        fieldsOk <= 1'b0;
                    if (offset == 9'h00D)                     secPerClus  <= rdData;
                    if (offset >= 9'h00E && offset <= 9'h00F) reserved    <= le16(reserved[15:8], rdData);
                    if (offset == 9'h010)                     twoFats     <= (rdData == 8'd2);
                    if (offset >= 9'h024 && offset <= 9'h027) fatSize     <= le32(fatSize[31:8], rdData);
                    if (offset >= 9'h02C && offset <= 9'h02F) rootCluster <= le32(rootCluster[31:8], rdData);
                end
                if (state == S_DIR_READ && !endSeen) begin
                    // Entries after the end-of-directory marker are leftovers: skip them.
                    if (entryByte == 5'd0) begin
                        nameOk <= nameByteOk(5'd0, rdData);
                        if (rdData == 8'h00) endSeen <= 1'b1;
                    end else if (entryByte <= 5'd11) begin
                        nameOk <= nameOk && nameByteOk(entryByte, rdData);
                    end
                    if (entryByte == 5'd4) tens <= rdData[3:0];
                    if (entryByte == 5'd5) ones <= rdData[3:0];
                    if (entryByte == 5'd20 || entryByte == 5'd21) clusHi <= le16(clusHi[15:8], rdData);
                    if (entryByte == 5'd26 || entryByte == 5'd27) clusLo <= le16(clusLo[15:8], rdData);
                    // Size bytes 28..31 (lowest first) against FILE_BYTES.
                    if (entryByte >= 5'd28)
                        sizeOk <= (entryByte == 5'd28 || sizeOk) && (rdData == fileBytesByte(entryByte[1:0]));
                    if (entryByte == 5'd31) entryEnd <= 1'b1;
                end
            end

            // ---- judge a finished directory entry (all its fields are in now) ----
            // clusOffset: shift left one bit per clock until done (x secPerClus).
            // A load below (hit or root) wins over a shift in the same clock.
            if (shiftLeft != 3'd0) begin
                clusOffset <= {clusOffset[30:0], 1'b0};
                shiftLeft  <= shiftLeft - 3'd1;
            end
            if (entryEnd && nameOk && fileNumOk) begin
                if (sizeOk && {clusHi, clusLo} >= 32'd2) begin
                    clusOffset <= clusMinus2;    // then shifted, then written
                    shiftLeft  <= spcShift;
                    hitPending <= 1'b1;
                    hitSlot    <= 4'(fileNum - 5'd1);
                end else begin
                    sizeBad <= 1'b1;
                end
            end
            // Shifting done: the table write happens now (block above).
            // (Entries are 32 bytes = hundreds of clocks apart, far more than
            // the <= 8 clocks a hit takes, so hits never overlap.)
            if (tableWe) begin
                hitPending         <= 1'b0;
                foundMask[hitSlot] <= 1'b1;
            end

            case (state)
                S_WAIT_CARD:
                    if (sdReady) state <= S_MBR_REQ;

                S_MBR_REQ: begin
                    rdLba    <= 32'd0;
                    rdStart  <= 1'b1;
                    offset   <= '0;
                    fieldsOk <= 1'b1;
                    state   <= S_MBR_READ;
                end

                S_MBR_READ:
                    if (rdDone) state <= S_MBR_CHECK;

                S_MBR_CHECK:
                    if (mbrOk) state <= S_BOOT_REQ;
                    else begin
                        fsErr <= ERR_MBR;
                        timer <= '0;
                        state <= S_FS_ERROR;
                    end

                S_BOOT_REQ: begin
                    rdLba    <= dataStart;      // = partition start (from the MBR)
                    rdStart  <= 1'b1;
                    offset   <= '0;
                    fieldsOk <= 1'b1;
                    state   <= S_BOOT_READ;
                end

                S_BOOT_READ:
                    if (rdDone) state <= S_BOOT_CHECK;

                S_BOOT_CHECK:
                    if (bootOk) state <= S_CALC_FAT;
                    else begin
                        fsErr <= ERR_BOOT;
                        timer <= '0;
                        state <= S_FS_ERROR;
                    end

                // One add per clock, all through the shared adder (addSum).
                S_CALC_FAT: begin
                    dataStart <= addSum;        // partition start + reserved
                    state     <= S_CALC_DATA1;
                end
                S_CALC_DATA1: begin
                    dataStart <= addSum;        // + fatSize
                    state     <= S_CALC_DATA2;
                end
                S_CALC_DATA2: begin
                    if (twoFats) dataStart <= addSum;   // + fatSize again
                    state <= S_CALC_ROOT1;
                end
                S_CALC_ROOT1: begin
                    clusOffset <= clusMinus2;   // rootCluster - 2, then shifted
                    shiftLeft  <= spcShift;
                    state      <= S_CALC_ROOT2;
                end
                S_CALC_ROOT2:
                    if (shiftLeft == 3'd0) begin
                        rdLba     <= addSum;    // dataStart + clusOffset = root directory
                        dirSector <= '0;
                        endSeen   <= 1'b0;
                        foundMask <= '0;
                        sizeBad   <= 1'b0;
                        state     <= S_DIR_REQ;
                    end

                S_DIR_REQ: begin
                    // rdLba already holds this sector (set in S_CALC_ROOT2 / S_DIR_NEXT)
                    rdStart <= 1'b1;
                    offset  <= '0;
                    state   <= S_DIR_READ;
                end

                S_DIR_READ:
                    if (rdDone) state <= S_DIR_NEXT;

                S_DIR_NEXT:
                    // Stop at the end marker or the end of the root's first cluster.
                    if (endSeen || dirSector == secPerClus - 8'd1) state <= S_DIR_CHECK;
                    else begin
                        dirSector <= dirSector + 8'd1;
                        rdLba     <= rdLba + 32'd1;   // the root's sectors are consecutive
                        state     <= S_DIR_REQ;
                    end

                S_DIR_CHECK:
                    // (The last hit left the pipeline long ago: rdDone comes
                    //  ~100 clocks after the last byte of the sector.)
                    if (sizeBad) begin
                        fsErr <= ERR_SIZE;
                        timer <= '0;
                        state <= S_FS_ERROR;
                    end else if (foundMask != ALL_FOUND) begin
                        fsErr <= ERR_MISSING;
                        timer <= '0;
                        state <= S_FS_ERROR;
                    end else begin
                        fsErr <= ERR_NONE;
                        state <= S_DONE;
                    end

                S_DONE: ;   // table valid

                default:    // S_FS_ERROR
                    if (timer >= TIMER_WIDTH'(RETRY_CLKS)) state <= S_WAIT_CARD;
            endcase

            // The card failed (or was pulled out): its data can't be trusted,
            // so start over once sd_controller has re-initialized it.
            if (sdErr != 4'd0 && state != S_FS_ERROR) state <= S_WAIT_CARD;
        end
    end

endmodule
