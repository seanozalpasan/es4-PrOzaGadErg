//---------------------------------------------
// File: wrap.sv   
// Author: Sean and Reid 
// Description: similar logic to the cap.sv module. However, this
                converts the rotary encoder count into a cursor
                position which may need to wrap around the screen.
                A clockwise rotation results in adding 1 to the position
                and a counterclockwise rotation results in subtracting
                1 from the position.
//---------------------------------------------

// Cursor position for one axis, kept inside 0..lim-1 with wrap-around.
//
// `in` is a rotaryEncoder's raw `out`. That count runs free (0..511, then
// rolls over), so it can't be the cursor position itself. Instead this module
// keeps its own position register (`out`) and moves it one step each time `in`
// moves one step:
//   - going up from lim-1 wraps to 0      (right/bottom edge -> left/top)
//   - going down from 0 wraps to lim-1    (left/top edge -> right/bottom)
//
// Detecting a step: the encoder's `out` changes by at most +/-1 per clock, so
// comparing only the low 2 bits of `in` with last clock's is enough:
//   (in - prev) mod 4 == 01 -> one step up
//   (in - prev) mod 4 == 11 -> one step down
//   (in - prev) mod 4 == 00 -> no change
// This also handles the encoder's own rollover (511 -> 0 is 11 -> 00, a +1),
// and `cap` never has to know how wide the encoder's counter is.
//
// `lim` is a port and not a parameter, so later it can depend on brush
// thickness (e.g. CANVAS_W - thiccness) without changing this module's users.

module wrap #(
    parameter int INIT = 0               // starting position (e.g. canvas center)
) (
    input  logic       clk,
    input  logic [9:0] lim,              // number of positions; out stays in 0..lim-1
    /* verilator lint_off UNUSEDSIGNAL */
    input  logic [9:0] in,               // encoder count; only bits [1:0] are needed
    /* verilator lint_on UNUSEDSIGNAL */
    output logic [9:0] out
);

    // Starts at 0 because the encoder's count starts at 0 at power-up.
    logic [1:0] prev = 2'b00;
    logic [1:0] delta;
    logic [9:0] pos = 10'(INIT);         // loaded into the flip-flops at configuration

    assign delta = in[1:0] - prev;

    always_ff @(posedge clk) begin
        prev <= in[1:0];
        if (delta == 2'b01)              // step up
            pos <= (pos >= lim - 10'd1) ? 10'd0 : pos + 10'd1;
        else if (delta == 2'b11)         // step down
            pos <= (pos == 10'd0) ? lim - 10'd1 : pos - 10'd1;
    end

    assign out = pos;

endmodule
