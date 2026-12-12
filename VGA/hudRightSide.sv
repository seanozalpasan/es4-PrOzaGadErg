module hudRightSide (
    input logic [9:0] rowr,
    input logic [9:0] colr,
    output logic [5:0] rgbr
);

always_comb begin
    rgbr = 6'b010101;
end

endmodule
