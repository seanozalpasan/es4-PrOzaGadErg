/*---------------------------------------------
// File: wrap.sv
// Author: Sean and Reid
// Description: similar logic to the cap.sv module. However, this
//              converts the rotary encoder count into a cursor
//              position which may need to wrap around the screen.
//              A clockwise rotation results in adding 1 to the position
//              and a counterclockwise rotation results in subtracting
//              1 from the position.
//---------------------------------------------
*/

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
