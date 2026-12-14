module pattern_gen (
    input logic clk,
    input logic rst,      // active high: clears all 3 canvas files to white
    input logic valid,
    input logic [9:0] row, col, cursorX, cursorY,
    input logic [5:0] color,
    input logic [2:0] thiccness,
    input logic [1:0] file,
    input logic penDown,         // 0 = the brush doesn't paint (SD load running)
    input logic editMode,        // 1 = show the blinking cursor marker (pen is up)
    // left HUD (hudLeftSide.sv): highlighted slot, icons shown, status color
    input logic [3:0] hudSlot,
    input logic [4:0] hudNum,
    input logic [5:0] hudStatus,
    output logic [5:0] rgb,

    // canvas host port (SD card save/load), passed straight to canvas.sv
    input  logic       hostReq,
    input  logic       hostWe,
    input  logic [1:0] hostFile,
    input  logic [7:0] hostX,
    input  logic [7:0] hostY,
    input  logic [5:0] hostWdata,
    output logic       hostAck,
    output logic [5:0] hostRdata
);

    logic [5:0] rgbc; //canvas color
    logic [5:0] rgbh; //hud color
    logic [5:0] rgbl; //left color
    logic [5:0] rgbr; // right color

    logic [1:0] regionh;
    logic [1:0] regionv;

    hudLeftSide lbar(.rowl(row), .coll(col), .rgbl(rgbl), .selected(hudSlot),
                     .numShown(hudNum), .status(hudStatus));
    hudRightSide rbar(.rowr(row), .colr(col), .rgbr(rgbr), .fillcol(color), .thiccness(thiccness));
    // The canvas gets the raw screen row/col: it is pipelined internally and
    // works ahead of the beam itself, so rgbc is already lined up with (row, col).
    canvas canva(.clk(clk), .rst(rst), .file(file), .row(row), .col(col), .rgbc(rgbc),
                .color(color), .cursorX(cursorX), .cursorY(cursorY), .thiccness(thiccness),
                .penDown(penDown), .hostReq(hostReq), .hostWe(hostWe), .hostFile(hostFile), .hostX(hostX),
                .hostY(hostY), .hostWdata(hostWdata), .hostAck(hostAck), .hostRdata(hostRdata));


    // The HUD gets raw screen coordinates; its position (canvas left edge 80,
    // HUD top row 360, plus the picker's own 44/14 inset) goes in as
    // parameters. Then its comparisons are against constants and nothing has
    // to subtract an offset first, which keeps the path short enough for 25 MHz.
    hud #(.HUD_X0(80 + 44), .HUD_Y0(360 + 14))
        hub(.color(color), .rowh(row), .colh(col), .rgbh(rgbh));

    // Edit mode: a blinking white/black 2x2 block at the cursor. It is drawn
    // here, on top of what the canvas outputs, and is never written to memory.
    logic curHit, curWhite;
    cursorBlink blink(.clk(clk), .row(row), .col(col), .cursorX(cursorX), .cursorY(cursorY),
                      .hit(curHit), .white(curWhite));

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
                if (editMode && curHit)
                    rgb = curWhite ? 6'b111111 : 6'b000000;   // blinking cursor
                else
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
