//---------------------------------------------
// File: cap.sv   
// Author: Reid and Sean
// Description: this takes the count from the rotary encoder
                and converts it to a clockwise rotation or a
                counterclockwise rotation. Logic used by brush
                thickness in top.sv
//---------------------------------------------

module cap #(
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
        // If there is a counterclockwise rotation
        if (delta == 2'b01) begin
            if (pos < lim - 10'd1)
                pos <= pos + 10'd1;
        end
        // If there is a clockwise rotation
        else if (delta == 2'b11) begin
            if (pos > 10'd0)
                pos <= pos - 10'd1;
        end
    end

    assign out = pos;

endmodule