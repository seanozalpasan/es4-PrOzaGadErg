module top (
    input logic pinA, pinB,
    output logic [3:0] out 
);

    logic clk;
    logic [7:0] counter;
    logic cw, ccw; 

SB_HFOSC #(
    .CLKHF_DIV("0b00")
    ) osc (
    .CLKHFPU(1'b1), // Power up
    .CLKHFEN(1'b1), // Enable
    .CLKHF(clk) // Clock output
);

rotary_encoder encoderA (
    .clk(clk),
    .reset(1'b0),
    .pinA(pinA),
    .pinB(pinB),
    .encoderPosCount(counter),
    .clockwise(cw),
    .counterclockwise(ccw)
);

assign out = counter[4:1];

endmodule