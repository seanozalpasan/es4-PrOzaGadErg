module cap (
    input logic [7:0] lim,
    input logic [9:0] in,
    output logic [9:0] out
);

always_comb begin
    if(in > lim) begin
        out = lim;
    end
    else if(in < 0) begin
        out = 0;
    end
    else begin
        out = in;
    end
end

endmodule