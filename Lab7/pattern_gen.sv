module pattern_gen (
    input logic valid,
    input logic [9:0] row,
    input logic [9:0] col,
    output logic [5:0] rgb
);

always_comb begin
    rgb = (valid) ? {3'(row / 10'd60), 3'(col / 10'd80)} : 6'd0;
end

endmodule
