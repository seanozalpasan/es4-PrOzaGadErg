module addrConvert (
input logic [9:0] row, col, //row 0 - 179, col 0 - 239
input logic [1:0] file,
output logic [16:0] addr
);

assign addr = 17'(row) + (17'(col) * 17'd180) + (17'(file) * 17'd43200);

endmodule
