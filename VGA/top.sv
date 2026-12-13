module top (
    input logic clk,
    input logic colorEncA, colorEncB, xEncA, xEncB, yEncA, yEncB, thiccEncA, thiccEncB,
    input logic [3:0] buttons,
    output logic [5:0] RGB,
    output logic HSYNC,
    output logic VSYNC
);

    logic pixclk;

    mypll pll(.clock_in(clk), .clock_out(pixclk));
    logic valid;
    logic [9:0] row, col, cursorXRaw, cursorYRaw, cursorX, cursorY;
    logic [2:0] thiccness, thiccnessRaw;
    logic [5:0] color;

    //outputs to the display
    logic [5:0] rgb;
    logic hsync, vsync;

    rotaryEncoder colorEnc(.clk(pixclk), .a_raw(colorEncA),
                    .b_raw(colorEncB), .out(color));

    // The canvas is 480x360 screen pixels, drawn as 2x2 blocks (canvas.sv
    // compares cursor to col/2, row/2), so the cursor lives on a 240x180 grid.
    localparam int CANVAS_W = 240;
    localparam int CANVAS_H = 180;

    rotaryEncoder xEnc(.clk(pixclk), .a_raw(xEncA),
                        .b_raw(xEncB), .out(cursorXRaw));

    rotaryEncoder yEnc(.clk(pixclk), .a_raw(yEncA),
                        .b_raw(yEncB), .out(cursorYRaw));

    rotaryEncoder thiccEnc(.clk(pixclk), .a_raw(thiccEncA),
                            .b_raw(thiccEncB), .out(thiccnessRaw));

    // cap turns each raw encoder count into a cursor position that starts in
    // the middle of the canvas and wraps around at the edges.
    wrap #(.INIT(CANVAS_W / 2)) xLimit(.clk(pixclk), .lim(10'(CANVAS_W)),
                        .in(cursorXRaw), .out(cursorX));

    wrap #(.INIT(CANVAS_H / 2)) yLimit(.clk(pixclk), .lim(10'(CANVAS_H)),
                        .in(cursorYRaw), .out(cursorY));

    cap #(.INIT(0)) thiccLimit(.clk(pixclk), .lim(10'd8),
                        .in(thiccnessRaw), .out(thiccness));

    pattern_gen screen(.clk(pixclk), .cursorX(cursorX),
                        .cursorY(cursorY), .color(color), .thiccness(thiccness),
                        .valid(valid), .row(row), .col(col), .rgb(rgb), .file(fileSelect));

    vga myvga(.pixclk(pixclk), .valid(valid), .row(row), .col(col), .vsync(vsync), .hsync(hsync));
    // Register every VGA output so the pins change once, cleanly, on each pixel
    // clock. Without this the pins show the color logic while it is still
    // settling, which shows up as streaks on screen. The syncs get the same
    // 1-clock delay as the color, so the image stays lined up.
    always_ff @(posedge pixclk) begin
        RGB   <= rgb;
        HSYNC <= ~hsync;
        VSYNC <= ~vsync;
    end

    logic [1:0] fileSelect;

    always_ff @(negedge buttons[1]) begin
        if(fileSelect == 2'b10)
            fileSelect <= 2'b00;
        else
            fileSelect <= fileSelect + 2'b01;
    end

endmodule
