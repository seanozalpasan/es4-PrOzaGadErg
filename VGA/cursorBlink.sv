/*
//---------------------------------------------
// File: cursorBlink.sv
// Author: Steven
// Description: does not use the canvas memory. The row and col come
//              from the VGA counters and pattern_gen. The outputs
//              tell pattern_gen if edit mod is on and it blinks
//              between black and white.
//---------------------------------------------
*/

// Blinking cursor marker for edit mode. DISPLAY ONLY: it never touches the
// canvas memory, it just tells pattern_gen "this screen pixel is part of the
// cursor block" (`hit`) and which color it is right now (`white`).
//
// The cursor is one grid pixel = a 2x2 block of screen pixels, in the same
// place the brush's center pixel would be painted:
//     screen columns 80 + 2*cursorX, +1      screen rows 2*cursorY, +1
//
// Timing: row/col come straight from the VGA counters and pattern_gen is
// combinational, so `hit` must be ready in the same clock as the (row, col) it
// is for. The comparisons would be a long path, so they are registered one
// clock EARLY instead: `colHit` is computed from the current column but
// describes the NEXT column, so it is compared against (first column - 1) and
// (first column). Everything pattern_gen sees is a flip-flop output.
//
// Blink: a frame counter that only ticks at the start of a frame, so the
// color never changes halfway down the screen. BLINK_BIT = 4 -> the color
// flips every 16 frames (~0.27 s), about 1.9 blinks per second.
module cursorBlink #(
    parameter int CANVAS_X0 = 80,    // screen column where the canvas starts
    parameter int BLINK_BIT = 4      // flips every 2**BLINK_BIT frames
) (
    input  logic       clk,
    input  logic [9:0] row,          // raw VGA counters
    input  logic [9:0] col,
    input  logic [9:0] cursorX,      // cursor on the 240x180 grid
    input  logic [9:0] cursorY,
    output logic       hit,          // this pixel is in the cursor block
    output logic       white         // 1 = white phase, 0 = black phase
);

    // First screen column of the block, minus 1 and exactly (registered: the
    // cursor changes rarely, one clock of delay does not matter).
    logic [9:0] colBefore, colFirst;
    always_ff @(posedge clk) begin
        colFirst  <= {cursorX[8:0], 1'b0} + 10'(CANVAS_X0);        // 2*x + 80
        colBefore <= {cursorX[8:0], 1'b0} + 10'(CANVAS_X0 - 1);    // 2*x + 79
    end

    logic colHit, rowHit;
    always_ff @(posedge clk) begin
        colHit <= (col == colBefore) || (col == colFirst);  // true for the next column
        rowHit <= (row[9:1] == cursorY[8:0]);               // both rows of the 2x2 block
    end

    assign hit = colHit && rowHit;

    logic [BLINK_BIT:0] frameCnt = '0;
    always_ff @(posedge clk)
        if (row == 10'd0 && col == 10'd0)
            frameCnt <= frameCnt + 1'b1;

    assign white = frameCnt[BLINK_BIT];

endmodule
