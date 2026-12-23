/*
//---------------------------------------------
// File:
// Author:
// Description:
//---------------------------------------------
*/

module pattern_gen (
    input logic clk, //pixel clock
    input logic rst, //1 = clears all 3 canvas files to white in SRAM
    input logic valid, //1 = we are on the actual VGA screen not on the porches or blanking

    //everything about the current screen state and brush settings
    input logic [9:0] row, col, cursorX, cursorY,
    input logic [5:0] color,
    input logic [2:0] thiccness,
    input logic [1:0] file,
    input logic penDown, // 0 = the brush doesn't paint (SD load running)
    input logic editMode, // 1 = show the blinking cursor marker (pen is up)

    //left HUD (hudLeftSide.sv): highlighted slot, icons shown, status color
    input logic [3:0] hudSlot,
    input logic [4:0] hudNum,
    input logic [5:0] hudStatus,

    //color result to output to screen
    output logic [5:0] rgb,

    //canvas host port (SD card save/load), passed straight to canvas.sv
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

    //what region we are in
    logic [1:0] regionh;
    logic [1:0] regionv;

    //each of the 4 sections of the screen; 1. the left side: save file icons
    hudLeftSide lbar(.rowl(row), .coll(col), .rgbl(rgbl), .selected(hudSlot),
                     .numShown(hudNum), .status(hudStatus));

    //2. right side: brush thickness meter
    hudRightSide rbar(.rowr(row), .colr(col), .rgbr(rgbr), .fillcol(color), .thiccness(thiccness));

    //3. the actual drawing canvas
    // The canvas gets the raw screen row/col: it is pipelined internally and
    // works ahead of the beam itself, so rgbc is already lined up with (row, col).
    canvas canva(.clk(clk), .rst(rst), .file(file), .row(row), .col(col), .rgbc(rgbc),
                .color(color), .cursorX(cursorX), .cursorY(cursorY), .thiccness(thiccness),
                .penDown(penDown), .hostReq(hostReq), .hostWe(hostWe), .hostFile(hostFile), .hostX(hostX),
                .hostY(hostY), .hostWdata(hostWdata), .hostAck(hostAck), .hostRdata(hostRdata));

    //4. The color choosing HUD
    //The HUD gets raw screen coordinates; its position (canvas left edge 80,
    // HUD top row 360, plus the picker's own 44/14 inset) goes in as
    // parameters. Then its comparisons are against constants and nothing has
    // to subtract an offset first, which keeps the path short enough for 25 MHz.
    hud #(.HUD_X0(80 + 44), .HUD_Y0(360 + 14))
        hub(.clk(clk), .color(color), .rowh(row), .colh(col), .rgbh(rgbh));

    // Edit mode: a blinking white/black 2x2 block at the cursor. It is drawn
    // here, on top of what the canvas outputs, and is never written to memory.
    // curHit/curWhite are lined up with (row, col) like rgbc, so the block
    // replaces the canvas color before the register stage below.
    logic curHit, curWhite;
    cursorBlink blink(.clk(clk), .row(row), .col(col), .cursorX(cursorX), .cursorY(cursorY),
                      .hit(curHit), .white(curWhite));

    logic [5:0] rgbcCur;   // canvas color, with the cursor marker on top
    assign rgbcCur = (editMode && curHit) ? (curWhite ? 6'b111111 : 6'b000000) : rgbc;

    // ------------------------------------------------------------------
    // Timing: one register stage between the HUD and the final mux.
    // The HUD colors (rgbl, rgbr, rgbh) are combinational from row/col, and
    // the slowest of them plus the region mux below plus the RGB register in
    // top.sv came to ~40 ns: about one whole 39.7 ns pixel clock, so builds
    // only met 25.175 MHz with lucky placement. So each source's color and
    // the region choice are registered here, and the mux works on those
    // registers. Every color goes through the same stage, so they stay lined
    // up with each other; rgb is now one clock later than (row, col), and
    // top.sv delays HSYNC/VSYNC by the same extra clock.
    // ------------------------------------------------------------------
    always_comb begin
        // What region are we in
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
        end else begin
            regionh = 2'b11;     // offscreen
            regionv = 2'b11;
        end
    end

    logic [5:0] rgbcQ, rgbhQ, rgblQ, rgbrQ; // the colors, one clock later
    logic [1:0] regionhQ, regionvQ;
    logic       validQ;
    always_ff @(posedge clk) begin
        rgbcQ    <= rgbcCur;
        rgbhQ    <= rgbh;
        rgblQ    <= rgbl;
        rgbrQ    <= rgbr;
        regionhQ <= regionh;
        regionvQ <= regionv;
        validQ   <= valid;
    end

    //Final mux, on registered inputs only (short path to top.sv's RGB register).
    always_comb begin
        if (!validQ)
            rgb = 6'd0;          // offscreen (blanking must be black)
        else if (regionhQ == 2'b01)
            rgb = rgbrQ;         // right side
        else if (regionhQ == 2'b10)
            rgb = rgblQ;         // left side
        else if (regionvQ == 2'b00)
            rgb = rgbcQ;         // middle: canvas
        else
            rgb = rgbhQ;         // middle: HUD
    end

endmodule
