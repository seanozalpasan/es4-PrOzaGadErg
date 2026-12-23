/*
//---------------------------------------------
// File:    
// Author:  
// Description: 
//---------------------------------------------
*/

// Shake-To-Erase: garbles the canvas on screen a little more with every
// step, until it is white. Works through the canvas host port, like
// canvas_clearer. Two kinds of pass, each touching a pseudo-random HALF of
// the drawn (non-white) pixels, with a new random pattern every pass:
//
// FADE pass (fadeStep, from imu_top: ~1/s light shake, ~3/s hard)
//   Each chosen pixel gets one step whiter: every 2-bit channel +1, stops at 3.
//       red 110000 -> 110101 -> 111010 -> 111111 (white)
//   Every 4th fade pass fades ALL drawn pixels, so whatever the random
//   choices were, everything is white after at most 12 fade passes.
//
// DRIP pass (shiftStep, from shift_pacer: 5/s light, 10/s hard)
//   Each chosen pixel moves down one grid row. The spot it leaves gets what
//   drips into it from above, or white. It lands on (replaces) whatever was
//   below, unless that pixel drips away at the same time. A chosen pixel in
//   the bottom row falls off the canvas. White pixels never move.
//     new(x,y) = above moves ? above : (this moves ? white : this)
//
// How a drip pass works
//   Rows go from the bottom up. For destination row y it reads row y-1 (the
//   pixel above) from the canvas. The pixel itself (row y) was read one row
//   earlier, as the "above" of row y+1, so it is kept in a one-row buffer
//   (block RAM) together with its random "moves" bit. That way each pixel is
//   read only once, and the same random choice is used both for where it
//   goes and for what it leaves behind. The pass starts at a virtual row 180
//   (below the canvas) that only fills the buffer with row 179.
//
// Cost: one read per pixel, plus a write where a pixel changes. 43,200 x ~8
// clocks is ~14 ms for a mostly white canvas, ~28 ms at most. At 10 drips +
// 3 fades per second the host port is busy well under half the time.
//
// Pending steps: a step that arrives while a pass runs, or while the host
// port is used by something else (canStart low), is held (one of each kind)
// and runs as soon as possible. Fades go first.

module canvas_eraser #(
    parameter int WIDTH  = 240,
    parameter int HEIGHT = 180
) (
    input  logic       clk,
    input  logic       rst,
    input  logic       fadeStep,   // 1-clk pulse: one fade pass
    input  logic       shiftStep,  // 1-clk pulse: one drip pass
    input  logic       canStart,   // nothing else is using the host port
    output logic       starting,   // a pass starts this clock (combinational)
    output logic       busy,
    output logic       done,       // 1-clk pulse: pass finished
    output logic       changed,    // with done: the pass changed at least one pixel

    // canvas host port (reads and writes)
    output logic       pixReq,
    output logic       pixWe,
    output logic [7:0] pixX,
    output logic [7:0] pixY,
    output logic [5:0] pixWdata,
    input  logic       pixAck,
    input  logic [5:0] pixRdata
);

    localparam logic [5:0] WHITE  = 6'b111111;
    localparam logic [7:0] LAST_X = 8'(WIDTH - 1);
    localparam logic [7:0] ROW_H  = 8'(HEIGHT);       // drip's virtual start row

    // One step whiter: every 2-bit channel +1, saturating at 3.
    function automatic logic [5:0] fadeToWhite(input logic [5:0] c);
        for (int ch = 0; ch < 3; ch++)
            fadeToWhite[2*ch +: 2] = (c[2*ch +: 2] == 2'd3) ? 2'd3 : c[2*ch +: 2] + 2'd1;
    endfunction

    // ---------------- pseudo-random bits ----------------
    // 16-bit maximal-length Galois LFSR, stepping every clock. A pixel
    // samples it when its decision is made; host-port accesses take a
    // varying number of clocks, so neighboring pixels see unrelated bits and
    // every pass gets a new pattern.
    logic [15:0] lfsr = 16'hACE1;
    always_ff @(posedge clk)
        lfsr <= {1'b0, lfsr[15:1]} ^ (lfsr[0] ? 16'hB400 : 16'h0000);
    logic rnd;
    assign rnd = lfsr[0];

    // ---------------- which pass, when ----------------
    logic fadePending, shiftPending;
    logic wantFade, wantShift, startFade;
    assign wantFade  = fadeStep  || fadePending;
    assign wantShift = shiftStep || shiftPending;
    assign starting  = (wantFade || wantShift) && !busy && canStart;
    assign startFade = starting && wantFade;          // fades go first

    // ---------------- row buffer (block RAM): row y's pixels ----------------
    // {moves, color}: the color read as "above" one row earlier, and whether
    // it was chosen to drip. Registered read, no reset (so it maps to RAM).
    logic [6:0] rowBuf [0:255];
    logic [6:0] bufQ;              // rowBuf[pixX], one clock later
    logic       bufWe;
    logic [6:0] bufWd;
    always_ff @(posedge clk) begin
        if (bufWe) rowBuf[pixX] <= bufWd;
        bufQ <= rowBuf[pixX];
    end

    // ---------------- the pass itself ----------------
    typedef enum logic [2:0] {
        E_IDLE,
        E_START,     // start a pixel: read it (fade) or the one above (drip)
        E_READ,      // wait for the read
        E_CALC,      // decide, maybe write
        E_WRITE,     // wait for the write
        E_NEXT       // next pixel / row, or finish
    } est_t;
    est_t state;

    logic       fading;      // this pass: 1 = fade, 0 = drip
    logic [1:0] fadeCount;   // fade passes so far; 3 -> this one fades all
    logic       fadeAll;
    logic [7:0] y;           // destination row (drip: starts at HEIGHT)
    logic [5:0] dataQ;       // pixel read in E_READ
    logic       noAbove;     // drip, top row: nothing above (white)
    logic       anyChange;

    // E_CALC's decisions (combinational)
    logic [5:0] above, cur, dest;
    logic       aboveMoves, curMoves, fadeIt;
    always_comb begin
        // fade: the pixel itself
        fadeIt     = (dataQ != WHITE) && (fadeAll || rnd);
        // drip: above = row y-1 (white at the top), cur = row y from the buffer
        above      = noAbove ? WHITE : dataQ;
        aboveMoves = (above != WHITE) && rnd;
        cur        = bufQ[5:0];
        curMoves   = bufQ[6];
        if (aboveMoves)    dest = above;
        else if (curMoves) dest = WHITE;
        else               dest = cur;
    end
    assign bufWe = (state == E_CALC) && !fading;
    assign bufWd = {aboveMoves, above};

    always_ff @(posedge clk) begin
        if (rst) begin
            state        <= E_IDLE;
            busy         <= 1'b0;
            done         <= 1'b0;
            changed      <= 1'b0;
            fadePending  <= 1'b0;
            shiftPending <= 1'b0;
            fadeCount    <= '0;
            fadeAll      <= 1'b0;
            fading       <= 1'b0;
            pixReq       <= 1'b0;
            pixWe        <= 1'b0;
            pixX         <= '0;
            pixY         <= '0;
            pixWdata     <= '0;
            y            <= '0;
            dataQ        <= '0;
            noAbove      <= 1'b0;
            anyChange    <= 1'b0;
        end else begin
            pixReq <= 1'b0;
            done   <= 1'b0;

            // Hold steps that can't start now (at most one of each kind).
            fadePending  <= wantFade  && !startFade;
            shiftPending <= wantShift && !(starting && !wantFade);

            case (state)
                E_IDLE:
                    if (starting) begin
                        busy      <= 1'b1;
                        fading    <= wantFade;
                        if (wantFade) begin
                            fadeAll   <= (fadeCount == 2'd3);
                            fadeCount <= fadeCount + 2'd1;
                        end
                        anyChange <= 1'b0;
                        pixX      <= '0;
                        y         <= wantFade ? ROW_H - 8'd1 : ROW_H;   // bottom up
                        state     <= E_START;
                    end

                E_START: begin
                    pixWe <= 1'b0;
                    if (fading) begin                // read the pixel itself
                        pixY    <= y;
                        pixReq  <= 1'b1;
                        noAbove <= 1'b0;
                        state   <= E_READ;
                    end else if (y != 8'd0) begin    // drip: read the pixel above
                        pixY    <= y - 8'd1;
                        pixReq  <= 1'b1;
                        noAbove <= 1'b0;
                        state   <= E_READ;
                    end else begin                   // top row: nothing above
                        noAbove <= 1'b1;
                        state   <= E_CALC;
                    end
                end

                E_READ:
                    if (pixAck) begin
                        dataQ <= pixRdata;
                        state <= E_CALC;
                    end

                E_CALC: begin
                    // (the drip pass writes {aboveMoves, above} into the
                    //  row buffer this clock: see bufWe)
                    state <= E_NEXT;
                    if (fading) begin
                        if (fadeIt) begin
                            pixY      <= y;
                            pixWdata  <= fadeToWhite(dataQ);
                            pixWe     <= 1'b1;
                            pixReq    <= 1'b1;
                            anyChange <= 1'b1;
                            state     <= E_WRITE;
                        end
                    end else if (y != ROW_H && dest != cur) begin
                        pixY      <= y;
                        pixWdata  <= dest;
                        pixWe     <= 1'b1;
                        pixReq    <= 1'b1;
                        anyChange <= 1'b1;
                        state     <= E_WRITE;
                    end
                end

                E_WRITE:
                    if (pixAck) state <= E_NEXT;

                default: begin                       // E_NEXT
                    state <= E_START;
                    if (pixX == LAST_X) begin
                        pixX <= '0;
                        if (y == 8'd0) begin         // top row done: pass over
                            busy    <= 1'b0;
                            done    <= 1'b1;
                            changed <= anyChange;
                            state   <= E_IDLE;
                        end else begin
                            y <= y - 8'd1;
                        end
                    end else begin
                        pixX <= pixX + 8'd1;
                    end
                end
            endcase
        end
    end

endmodule
