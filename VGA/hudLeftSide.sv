module hudLeftSide (
    input logic [9:0] rowl,
    input logic [9:0] coll,
    output logic [5:0] rgbl
);

always_comb begin
    rgbl = coll % 6'd63;
end

endmodule
