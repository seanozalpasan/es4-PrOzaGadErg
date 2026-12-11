module pattern_gen (
    input logic valid,
    input logic [9:0] row,
    input logic [9:0] col,
    input logic [5:0] color,
    output logic [5:0] rgb
);

    logic [5:0] rgbc;
    logic [5:0] rgbh;

    logic [1:0] regionh;
    logic [1:0] regionv;

    canvas canva(.rowc(row), .colc(col - 10'd80), .rgbc(rgbc), .color(color), .cursorX(10'd60), .cursorY(10'd60));
    // The HUD gets raw screen coordinates; its position (canvas left edge 80,
    // HUD top row 360, plus the picker's own 44/14 inset) goes in as
    // parameters. Then its comparisons are against constants and nothing has
    // to subtract an offset first, which keeps the path short enough for 25 MHz.
    hud #(.HUD_X0(80 + 44), .HUD_Y0(360 + 14))
        hub(.color(color), .rowh(row), .colh(col), .rgbh(rgbh));

always_comb begin

    //What region are we in

    if (valid) begin
        if (col <= 10'd79)
            regionh = 2'd2; // leftside
        else if (col <= 10'd559)
            regionh = 2'd0; // canvas
        else if (col <= 10'd639)
            regionh = 2'd1; // rightside
        else
            regionh = 2'd3; // out of bounds


        if (row <= 10'd359)
            regionv = 2'd0; // canvas
        else if (row <= 10'd479)
            regionv = 2'd1; // hud
        else
            regionv = 2'd3; // out of bounds

        //set rgb

        if (~(regionh == 2'd0)) begin
            //the sides
            rgb = 6'd0;
        end else begin
            //in da middle
            if (regionv == 2'd0) begin //canvas
                rgb = rgbc;
            end else begin //hud
                rgb = rgbh;
            end
        end

    end else begin
        //offscreen
        rgb = 6'd0;
        regionh = 2'd3;
        regionv = 2'd3;
    end

end

endmodule