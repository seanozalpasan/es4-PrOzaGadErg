module hudRightSide (
    input logic [9:0] rowr,
    input logic [9:0] colr,
    output logic [5:0] rgbr
);

    logic [2:0] thick = 3'd5;
    logic thing;
    thicknessIcon icon(.row(8'(rowr) - 8'd96), .col(6'(colr)), .thickness(thick), .pixel(thing));

always_comb begin
    if (thing && colr > 10'd15 && (rowr > 10'd95 && rowr < 10'd352))
        rgbr = 6'b111111;
    else
        rgbr = 6'd0;
end

endmodule
