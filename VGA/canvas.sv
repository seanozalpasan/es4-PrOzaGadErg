/*
//---------------------------------------------
// File: canvas.sv
// Author: Steven, Reid, Sean, Winslow
// Description:
//---------------------------------------------
*/

// Canvas: 480x360 screen pixels starting at screen column 80, drawn as 2x2
// blocks -> a 240x180 grid. Three save files are kept in SPRAM; the active
// one is shown, and the brush (pen always down) paints into it.
//
// ---------------------------------------------------------------- memory ---
// The iCE40UP5K's block RAM (120 Kbit) can't hold even one 240x180x6-bit
// canvas (253 Kbit), so the canvases live in the four SPRAM blocks
// (SB_SPRAM256KA, each 16K words x 16 bits = 1 Mbit total).
//
// Packing: 2 grid pixels per 16-bit word, one per BYTE:
//     word[15:8] = pixel 1 (odd gx)    word[7:0] = pixel 0 (even gx)
//     (bits [15:14] and [7:6] are unused)
// SPRAM's MASKWREN writes 4-bit nibbles separately, so a byte-aligned pixel
// can be written on its own, without a read-modify-write.
//
// Size: 120 words per grid row x 180 rows = 21,600 words per file;
// 3 files = 64,800 words, which fits in 4 x 16,384 = 65,536.
// Word address = file*21600 + gy*120 + gx/2. Its top 2 bits pick the SPRAM
// block, and the low 14 bits are the address inside that block.
//
// Colors are stored INVERTED (~color), so an all-zero memory shows as white.
//
// --------------------------------------------------------------- schedule ---
// SPRAM has one port: each clock it can read OR write. One word covers
// 4 screen columns (2 grid pixels x 2 screen pixels each), so the memory
// works in repeating 4-clock slots, one word per slot:
//     phase 0: read the word
//     phase 1: latch it for the display (DATAOUT goes undefined after a
//              write, so it must be saved first); write pixel 0 if in brush
//     phase 2: host port (SD card save/load), otherwise idle
//     phase 3: write pixel 1 if in brush
// The memory side therefore runs MEM_AHEAD = 2 columns ahead of the pixel
// being displayed, so the latched word is ready exactly when it is needed.
// The brush test (2-clock pipeline) runs BRUSH_AHEAD = 4 columns ahead, so
// its answer for a pixel arrives in that pixel's write phase.
// New strokes appear on screen from the next frame (16 ms), since a word is
// read before it is written.
//
// The active file only changes at the start of a frame, so one frame never
// shows the top of one file and the bottom of another.
//
// -------------------------------------------------------------- host port ---
// Lets the SD card logic read or write one grid pixel of ANY file, using the
// free phase 2 (one access per 4 clocks, far faster than the SD card needs).
//   hostReq (1 clk) with hostWe, hostFile, hostX/hostY (grid), hostWdata
//   -> some clocks later hostAck (1 clk); for a read, hostRdata is valid with it.
// hostWdata / hostRdata are DISPLAYED colors (RRGGBB); the inversion for
// storage happens in here. One request at a time: new hostReq pulses are
// ignored until the hostAck. Requests wait while the clear sweep runs.
// A read issued in phase 2 shows on DATAOUT during phase 3; phase 3 may be a
// brush write, after which DATAOUT is undefined, so it is captured at the
// end of phase 3 (like the display word at the end of phase 1).
//
// ------------------------------------------------------------ clear sweep ---
// SPRAM is NOT loaded by the bitstream: at power-up it holds random data
// (the "noise" seen in step 2). So after rst, a sweep writes 0 (= white,
// since colors are stored inverted) to every word. All four blocks are
// written in parallel at the same address, so the sweep takes 16,384 clocks
// (~0.65 ms at 25 MHz), over before the monitor has even synced. While it
// runs, the sweep owns the SPRAM port and the canvas shows white.

module canvas (
    input  logic       clk,
    input  logic       rst,              // active high, synchronous: clear all 3 files
    input  logic [1:0] file,             // selected save file 0..2 (from top)
    input  logic [9:0] row,              // screen row (raw VGA counter)
    input  logic [9:0] col,              // screen col (raw VGA counter)
    input  logic [5:0] color,            // brush color (RRGGBB)
    input  logic [9:0] cursorX, cursorY, // brush center on the 240x180 grid
    input  logic [2:0] thiccness,        // brush radius - 1 (radius 1..8)
    input  logic       penDown,          // 0 = brush doesn't paint (e.g. while loading)
    output logic [5:0] rgbc,             // color of the canvas pixel at (row, col)

    // host port (see header)
    input  logic       hostReq,          // 1-clk pulse: start an access
    input  logic       hostWe,           // 1 = write, 0 = read
    input  logic [1:0] hostFile,         // file 0..2
    input  logic [7:0] hostX,            // grid column 0..239
    input  logic [7:0] hostY,            // grid row 0..179
    input  logic [5:0] hostWdata,        // color to write (displayed RRGGBB)
    output logic       hostAck,          // 1-clk pulse: access done
    output logic [5:0] hostRdata         // color read (displayed RRGGBB)
);

    localparam logic [9:0]  CANVAS_X0      = 10'd80;    // left edge (screen col)
    localparam logic [9:0]  CANVAS_W_PX    = 10'd480;   // width in screen pixels
    localparam logic [9:0]  CANVAS_H_PX    = 10'd360;   // height in screen pixels
    localparam logic [15:0] WORDS_PER_FILE = 16'd21600; // 120 words x 180 rows
    localparam int          MEM_AHEAD      = 2;         // memory column lead (see schedule)
    localparam int          BRUSH_AHEAD    = MEM_AHEAD + 2; // + brush pipeline depth

    // ------------------------------------------------ active file ---------
    logic [1:0] fileQ = 2'd0;
    always_ff @(posedge clk)
        if (row == 10'd0 && col == 10'd0)   // start of a frame
            fileQ <= file;

    // ------------------------------------------------ column counters -----
    // Canvas-relative columns, ahead of the displayed one (col - CANVAS_X0).
    // They are registers, so they are computed from LAST clock's col: hence
    // the extra "+ 1". Before the canvas they wrap to large values (>= 480),
    // which simply count as "outside the canvas".
    logic [9:0] mcol, bcol, mrow;
    always_ff @(posedge clk) begin
        mcol <= col - (CANVAS_X0 - 10'(MEM_AHEAD) - 10'd1);   // = displayed + MEM_AHEAD
        bcol <= col - (CANVAS_X0 - 10'(BRUSH_AHEAD) - 10'd1); // = displayed + BRUSH_AHEAD
        mrow <= row;   // row only changes at col 0, far from the canvas
    end

    logic [1:0] phase;
    assign phase = mcol[1:0];

    logic memValid;   // memory column/row are inside the canvas
    assign memValid = (mcol < CANVAS_W_PX) && (mrow < CANVAS_H_PX);

    // ------------------------------------------------ brush test ----------
    // Same math as step 1, on the brush column. Radius <= 8, so a pixel with
    // |dx| >= 8 or |dy| >= 8 is never in the brush; otherwise |dx|,|dy| < 8
    // and their squares come from a small lookup instead of multipliers.
    logic [9:0] gxB, gyB;
    assign gxB = {1'b0, bcol[9:1]};
    assign gyB = {1'b0, row[9:1]};

    // |a - b|: both differences side by side, then pick one (parallel carry chains).
    function automatic logic [9:0] absDiff(input logic [9:0] a, input logic [9:0] b);
        absDiff = (a >= b) ? a - b : b - a;
    endfunction

    function automatic logic [5:0] sq3(input logic [2:0] v);
        sq3 = 6'(v) * 6'(v);
    endfunction

    // Stage 1 (register): clamped distances.
    logic [9:0] adx, ady;
    assign adx = absDiff(cursorX, gxB);
    assign ady = absDiff(cursorY, gyB);

    logic [2:0] dxNear, dyNear;
    logic       far;
    always_ff @(posedge clk) begin
        dxNear <= adx[2:0];
        dyNear <= ady[2:0];
        far    <= (adx[9:3] != 7'd0) || (ady[9:3] != 7'd0);
    end

    // Stage 2 (register): dx^2 + dy^2 < radius^2.
    logic [6:0] dist2, radius, radius2;
    assign dist2   = 7'(sq3(dxNear)) + 7'(sq3(dyNear));
    assign radius  = 7'(thiccness) + 7'd1;
    assign radius2 = 7'(radius * radius);

    logic inBrushQ;   // in brush, for the pixel at mcol this clock
    always_ff @(posedge clk)
        inBrushQ <= !far && (dist2 < radius2);

    // ------------------------------------------------ address -------------
    // Start of the current grid row in memory, recomputed every clock but
    // only changing once per row. gy*120 = gy*128 - gy*8 (shifts, no multiplier).
    logic [7:0]  gyM;
    logic [15:0] fileBase, rowBase;
    assign gyM = mrow[8:1];

    // First word of a file.
    function automatic logic [15:0] fileStart(input logic [1:0] f);
        case (f)
            2'd1:    fileStart = WORDS_PER_FILE;
            2'd2:    fileStart = WORDS_PER_FILE * 16'd2;
            default: fileStart = 16'd0;
        endcase
    endfunction

    assign fileBase = fileStart(fileQ);

    always_ff @(posedge clk)
        rowBase <= fileBase + {1'b0, gyM, 7'd0} - {5'd0, gyM, 3'd0};

    logic [15:0] addr;   // word for the current slot (constant during the slot)
    assign addr = rowBase + {8'd0, mcol[9:2]};

    // ------------------------------------------------ clear sweep ---------
    // Starts as 1, so the sweep also runs right after configuration, even
    // before rst is ever pulsed.
    logic        clearing  = 1'b1;
    logic [13:0] clearAddr = 14'd0;      // same word in all 4 blocks at once
    always_ff @(posedge clk) begin
        if (rst) begin
            clearing  <= 1'b1;
            clearAddr <= 14'd0;
        end else if (clearing) begin
            clearAddr <= clearAddr + 14'd1;
            if (clearAddr == 14'h3FFF)   // last word written
                clearing <= 1'b0;
        end
    end

    logic [15:0] dout [0:3];          // SPRAM read data, one per block

    // ------------------------------------------------ host port -----------
    // Every input is registered first, and the address is built over two
    // clocks, so none of this lengthens the display/brush timing paths.
    // Control flags start idle at configuration (like `clearing` below),
    // so the port works even before rst is ever pulsed.
    logic        hostPending   = 1'b0;   // an access is in progress
    logic [1:0]  hostAddrStage = 2'd0;   // 0: latched, 1: row base done, 2: address ready
    logic        hostWeQ;
    logic [1:0]  hostFileQ;
    logic [7:0]  hostXQ, hostYQ;
    logic [5:0]  hostWdataQ;
    logic [15:0] hostRowBase, hostAddr;
    logic        hostGo      = 1'b0;     // this clock (phase 2) is the host access
    logic        hostCapture = 1'b0;     // this clock (phase 3) holds the read data
    initial hostAck = 1'b0;

    always_ff @(posedge clk) begin
        if (rst) begin
            hostPending   <= 1'b0;
            hostAddrStage <= 2'd0;
            hostGo        <= 1'b0;
            hostCapture   <= 1'b0;
            hostAck       <= 1'b0;
        end else begin
            hostAck     <= 1'b0;
            hostCapture <= hostGo;
            // Phase 1 now -> phase 2 next clock: start the access then.
            hostGo <= hostPending && hostAddrStage == 2'd2 && !hostGo && !hostCapture
                   && !clearing && phase == 2'd1;

            if (!hostPending) begin
                if (hostReq) begin
                    hostPending   <= 1'b1;
                    hostAddrStage <= 2'd0;
                    hostWeQ       <= hostWe;
                    hostFileQ     <= hostFile;
                    hostXQ        <= hostX;
                    hostYQ        <= hostY;
                    hostWdataQ    <= hostWdata;
                end
            end else begin
                if (hostAddrStage == 2'd0) begin
                    // gy*120 = gy*128 - gy*8, like rowBase above.
                    hostRowBase   <= fileStart(hostFileQ) + {1'b0, hostYQ, 7'd0} - {5'd0, hostYQ, 3'd0};
                    hostAddrStage <= 2'd1;
                end else if (hostAddrStage == 2'd1) begin
                    hostAddr      <= hostRowBase + {9'd0, hostXQ[7:1]};
                    hostAddrStage <= 2'd2;
                end
                if (hostCapture) begin
                    // End of phase 3: take the word read in phase 2.
                    hostRdata   <= ~(hostXQ[0] ? dout[hostAddr[15:14]][13:8]
                                               : dout[hostAddr[15:14]][5:0]);
                    hostAck     <= 1'b1;
                    hostPending <= 1'b0;
                end
            end
        end
    end

    logic [3:0]  hostMask;
    logic [15:0] hostWord;
    assign hostMask = hostXQ[0] ? 4'b1100 : 4'b0011;                 // odd gx: high byte
    assign hostWord = {2'b00, ~hostWdataQ, 2'b00, ~hostWdataQ};       // stored inverted

    // ------------------------------------------------ SPRAM ---------------
    logic        we;                    // write this clock
    logic [3:0]  mask;                  // which nibbles (= which pixel) to write
    logic [15:0] wdata;
    // penDown is registered so it adds only one flip-flop input to `we`'s logic.
    logic        penQ = 1'b1;
    always_ff @(posedge clk) penQ <= penDown;
    assign we    = penQ && memValid && inBrushQ && (phase == 2'd1 || phase == 2'd3);
    assign mask  = (phase == 2'd1) ? 4'b0011 : 4'b1100;   // pixel 0 : pixel 1
    assign wdata = {2'b00, ~color, 2'b00, ~color};        // same byte for either pixel

    // While clearing, the sweep drives every block: write 0 to all nibbles.
    // In the host's phase-2 slot the host drives address, data and mask.
    logic [13:0] ramAddr;
    logic [15:0] ramData;
    logic [3:0]  ramMask;
    assign ramAddr = clearing ? clearAddr : (hostGo ? hostAddr[13:0] : addr[13:0]);
    assign ramData = clearing ? 16'd0     : (hostGo ? hostWord       : wdata);
    assign ramMask = clearing ? 4'b1111   : (hostGo ? hostMask       : mask);

    for (genvar b = 0; b < 4; b++) begin : bank
        SB_SPRAM256KA spram (
            .ADDRESS    (ramAddr),
            .DATAIN     (ramData),
            .MASKWREN   (ramMask),
            // clear: all blocks; drawing / host write: only the block that holds the word
            .WREN       (clearing || (we && addr[15:14] == 2'(b))
                                  || (hostGo && hostWeQ && hostAddr[15:14] == 2'(b))),
            .CHIPSELECT (1'b1),                         // all blocks read every clock; one is used
            .CLOCK      (clk),
            .STANDBY    (1'b0),
            .SLEEP      (1'b0),
            .POWEROFF   (1'b1),                         // active low: 1 = powered on
            .DATAOUT    (dout[b])
        );
    end

    // ------------------------------------------------ display -------------
    logic [1:0]  readBank;   // which block the phase-0 read came from
    logic [15:0] dispWord;   // word being displayed (2 grid pixels)
    always_ff @(posedge clk) begin
        if (phase == 2'd0) readBank <= addr[15:14];
        if (phase == 2'd1) dispWord <= dout[readBank];
    end

    // The displayed column is mcol - 2. Screen columns 4k, 4k+1 show pixel 0
    // (mcol phase 2, 3); columns 4k+2, 4k+3 show pixel 1 (mcol phase 0, 1).
    logic [5:0] stored;
    assign stored = mcol[1] ? dispWord[5:0] : dispWord[13:8];
    // Stored inverted, so 0 = white. White while the sweep runs: the display
    // word may hold random data from before the clear.
    assign rgbc   = clearing ? 6'b111111 : ~stored;

endmodule
