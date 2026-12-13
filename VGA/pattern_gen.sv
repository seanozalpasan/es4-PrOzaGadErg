module pattern_gen (
    input logic clk,
    input logic valid,
    input logic [9:0] row, col, cursorX, cursorY,
    input logic [5:0] color,
    input logic [2:0] thiccness,
    input logic [1:0] file,
    output logic [5:0] rgb
);

    logic [5:0] rgbc; //canvas color
    logic [5:0] rgbh; //hud color
    logic [5:0] rgbl; //left color
    logic [5:0] rgbr; // right color

    logic [1:0] regionh;
    logic [1:0] regionv;

    hudLeftSide lbar(.rowl(row), .coll(col), .rgbl(rgbl), .file(file));
    hudRightSide rbar(.rowr(row), .colr(col), .rgbr(rgbr), .fillcol(color), .thiccness(thiccness));
    // The canvas is pipelined: its rgbc answer comes CANVAS_LATENCY clocks
    // after it sees a column. So it is given the column that many pixels
    // ahead (col - 80 + CANVAS_LATENCY), and its answer lands on time.
    // The canvas' left edge is screen column 80.
    localparam int CANVAS_LATENCY = 1;
    canvas #(.LATENCY(CANVAS_LATENCY)) canva(.clk(clk), .file(file), .rowc(row),
                .colc(col - 10'(80 - CANVAS_LATENCY)), .rgbc(rgbc),
                .color(color), .cursorX(cursorX), .cursorY(cursorY), .thiccness(thiccness));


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
            regionh = 2'b10; // leftside
        else if (col <= 10'd559)
            regionh = 2'b00; // middle
        else if (col <= 10'd639)
            regionh = 2'b01; // rightside
        else
            regionh = 2'b11; // out of bounds


        if (row <= 10'd359)
            regionv = 2'b00; // canvas
        else if (row <= 10'd479)
            regionv = 2'b01; // hud
        else
            regionv = 2'b11; // out of bounds

        //set rgb

        if (regionh == 2'b01) begin
            //right side
            rgb = rgbr;
        end else if (regionh == 2'b10) begin
            //left side
            rgb = rgbl;
        end else begin
            //middle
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
