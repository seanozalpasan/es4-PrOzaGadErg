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
        S_CALC_ROOT1,  // rootLba = dataStart + (rootCluster - 2) * secPerClus
        S_CALC_ROOT2,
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

    // MBR fields
    logic [7:0]  partType;
    logic [31:0] partStart;
    logic [15:0] sig;         // {byte 510, byte 511}, good = 0x55AA

    // Boot-sector fields
    logic [15:0] bytesPerSec;
    logic [15:0] reserved;
    logic [7:0]  numFats;
    logic [15:0] fatSize16;
    logic [31:0] fatSize;

    // Root directory scan
    logic [31:0] rootLba;      // first sector of the root directory
    logic [31:0] clusOffset;   // (cluster - 2) * secPerClus, shared by the calcs
    logic [7:0]  dirSector;    // which sector of the root cluster we're reading
    logic        endSeen;      // an end-of-directory entry was seen

    // Current directory entry, collected byte by byte
    logic        nameOk;       // name bytes so far match "DRAW??  BMP", attr ok
    logic [3:0]  tens, ones;   // the two digits
    logic [15:0] clusHi, clusLo;
    logic [31:0] fileSize;
    logic        entryEnd;     // pulse: the last byte of an entry was just collected

    // Matched entries go through a 2-stage pipeline into the table:
    //   hit -> clusOffset = (cluster - 2) << shift -> table[slot] = dataStart + clusOffset
    logic        hitValid, hitValid2;
    logic [3:0]  hitSlot, hitSlot2;
    logic [31:0] hitCluster;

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
        mbrOk  = (sig == 16'h55AA)
              && (partType == 8'h0B || partType == 8'h0C)
              && (partStart != 32'd0);
        bootOk = (sig == 16'h55AA)
              && (bytesPerSec == 16'd512)
              && (secPerClus != 8'd0)
              && ((secPerClus & (secPerClus - 8'd1)) == 8'd0)   // power of 2
              && (numFats == 8'd1 || numFats == 8'd2)
              && (fatSize16 == 16'd0)                           // FAT32, not FAT12/16
              && (fatSize != 32'd0)
              && (rootCluster >= 32'd2);
    end

    // ---------------- slot table: 16 x 32-bit LBAs ----------------
    // Kept in its own block with no reset and a registered read, so it can
    // become block RAM instead of 512 flip-flops.
    logic [31:0] lbaTable [0:NUM_SLOTS-1];
    always_ff @(posedge clk) begin
        if (hitValid2) lbaTable[hitSlot2] <= dataStart + clusOffset;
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
            partType    <= '0;
            partStart   <= '0;
            sig         <= '0;
            bytesPerSec <= '0;
            secPerClus  <= '0;
            reserved    <= '0;
            numFats     <= '0;
            fatSize16   <= '0;
            fatSize     <= '0;
            rootCluster <= '0;
            dataStart   <= '0;
            rootLba     <= '0;
            clusOffset  <= '0;
            dirSector   <= '0;
            endSeen     <= 1'b0;
            nameOk      <= 1'b0;
            tens        <= '0;
            ones        <= '0;
            clusHi      <= '0;
            clusLo      <= '0;
            fileSize    <= '0;
            entryEnd    <= 1'b0;
            hitValid    <= 1'b0;
            hitValid2   <= 1'b0;
            hitSlot     <= '0;
            hitSlot2    <= '0;
            hitCluster  <= '0;
            foundMask   <= '0;
            sizeBad     <= 1'b0;
            timer       <= '0;
        end else begin
            rdStart   <= 1'b0;
            entryEnd  <= 1'b0;
            hitValid  <= 1'b0;
            hitValid2 <= 1'b0;
            if (timer != '1) timer <= timer + 1'b1;

            // ---- collect fields from the byte stream ----
            if (rdValid) begin
                offset <= offset + 9'd1;
                if (offset == 9'd510) sig <= {rdData, sig[7:0]};
                if (offset == 9'd511) sig <= {sig[15:8], rdData};
                if (state == S_MBR_READ) begin
                    if (offset == 9'h1C2) partType <= rdData;
                    if (offset >= 9'h1C6 && offset <= 9'h1C9) partStart <= le32(partStart[31:8], rdData);
                end
                if (state == S_BOOT_READ) begin
                    if (offset >= 9'h00B && offset <= 9'h00C) bytesPerSec <= le16(bytesPerSec[15:8], rdData);
                    if (offset == 9'h00D)                     secPerClus  <= rdData;
                    if (offset >= 9'h00E && offset <= 9'h00F) reserved    <= le16(reserved[15:8], rdData);
                    if (offset == 9'h010)                     numFats     <= rdData;
                    if (offset >= 9'h016 && offset <= 9'h017) fatSize16   <= le16(fatSize16[15:8], rdData);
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
                    if (entryByte >= 5'd28) fileSize <= le32(fileSize[31:8], rdData);
                    if (entryByte == 5'd31) entryEnd <= 1'b1;
                end
            end

            // ---- judge a finished directory entry (all its fields are in now) ----
            if (entryEnd && nameOk && fileNumOk) begin
                if (fileSize == 32'(FILE_BYTES) && {clusHi, clusLo} >= 32'd2) begin
                    hitValid   <= 1'b1;
                    hitSlot    <= 4'(fileNum - 5'd1);
                    hitCluster <= {clusHi, clusLo};
                end else begin
                    sizeBad <= 1'b1;
                end
            end
            // Pipeline stage 1: cluster -> sector offset.
            if (hitValid) begin
                clusOffset <= (hitCluster - 32'd2) << spcShift;
                hitValid2  <= 1'b1;
                hitSlot2   <= hitSlot;
            end
            // Pipeline stage 2 (table write, in the block above).
            if (hitValid2) foundMask[hitSlot2] <= 1'b1;

            case (state)
                S_WAIT_CARD:
                    if (sdReady) state <= S_MBR_REQ;

                S_MBR_REQ: begin
                    rdLba   <= 32'd0;
                    rdStart <= 1'b1;
                    offset  <= '0;
                    sig     <= '0;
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
                    rdLba   <= partStart;
                    rdStart <= 1'b1;
                    offset  <= '0;
                    sig     <= '0;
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

                // One 32-bit add per clock keeps the carry chains short (timing).
                S_CALC_FAT: begin
                    dataStart <= partStart + {16'd0, reserved};
                    state     <= S_CALC_DATA1;
                end
                S_CALC_DATA1: begin
                    dataStart <= dataStart + fatSize;
                    state     <= S_CALC_DATA2;
                end
                S_CALC_DATA2: begin
                    if (numFats == 8'd2) dataStart <= dataStart + fatSize;
                    state <= S_CALC_ROOT1;
                end
                S_CALC_ROOT1: begin
                    clusOffset <= (rootCluster - 32'd2) << spcShift;
                    state      <= S_CALC_ROOT2;
                end
                S_CALC_ROOT2: begin
                    rootLba   <= dataStart + clusOffset;
                    dirSector <= '0;
                    endSeen   <= 1'b0;
                    foundMask <= '0;
                    sizeBad   <= 1'b0;
                    state     <= S_DIR_REQ;
                end

                S_DIR_REQ: begin
                    rdLba   <= rootLba + {24'd0, dirSector};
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
