module hudRightSide (
    input logic [9:0] rowr,
    input logic [9:0] colr,
    output logic [5:0] rgbr
);

    logic thing;
    saveFileIcon icon(.row(rowr), .col(colr), .pixel(thing));

always_comb begin
    if (rowr < 10'd64 & colr < 10'd64) begin
        if (thing)
            rgbr = 6'b111111;
        else
            rgbr = 6'b000000;
    end else begin
        rgbr = rowr + colr;
    end

end

endmodule
