module top (
    input logic clk,
    input logic colorEncA, colorEncB, xEncA, xEncB, yEncA, yEncB, thiccEncA, thiccEncB,
    output logic [5:0] RGB,
    output logic HSYNC,
    output logic VSYNC
);

    logic pixclk;

    mypll pll(.clock_in(clk), .clock_out(pixclk));

    logic valid;
    logic [9:0] row, col, cursorXRaw, cursorYRaw, cursorX, cursorY;
    logic [2:0] thiccness;
    logic [5:0] color;

    //outputs to the display
    logic [5:0] rgb;
    logic hsync, vsync;

    rotaryEncoder colorEnc(.clk(pixclk), .a_raw(colorEncA), 
                    .b_raw(colorEncB), .out(color));

    rotaryEncoder xEnc(.clk(pixclk), .a_raw(xEncA), 
                        .b_raw(xEncB), .out(cursorXRaw));

    rotaryEncoder yEnc(.clk(pixclk), .a_raw(yEncA), 
                        .b_raw(yEncB), .out(cursorYRaw));

    //needs changing --> put stuff in cap module
    //into the rotaryEncoder module
    cap xLimit(.lim(240), .in(cursorXRaw), .out(cursorX));
    cap yLimit(.lim(240), .in(cursorYRaw), .out(cursorY));

    // rotaryEncoder transEnc(.clk(pixclk), .a_raw(thiccEncA), 
    //                     .b_raw(thiccEncB), .out(thiccness));
    
    pattern_gen screen(.cursorX(cursorX), 
                        .cursorY(cursorY), .color(color), 
                        .valid(valid), .row(row), .col(col), .rgb(rgb));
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

endmodule
