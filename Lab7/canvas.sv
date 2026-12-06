module canvas (
    input logic [9:0] rowc,
    input logic [9:0] colc,
    output logic [5:0] rgbc
);

always_comb begin
    rgbc = {6'(rowc / 8 + colc / 8)};
end

endmodule
