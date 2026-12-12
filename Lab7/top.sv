module top (
    input logic clk,
    output logic [5:0] RGB,
    output logic HSYNC,
    output logic VSYNC
);

    logic pixclk;

    mypll pll(.clock_in(clk), .clock_out(pixclk));

    //inputs to the display
    logic valid;
    logic [9:0] row;
    logic [9:0] col;
    logic [5:0] color;


    //temporary to make sure that color switching works
    logic[29:0] counter;
    always_ff @(posedge pixclk) begin
        counter <= counter + 26'd1;
        color <= counter[27:22];
    end

    //outputs to the display
    logic [5:0] rgb;
    logic hsync, vsync;

    vga myvga(.pixclk(pixclk), .valid(valid), .row(row), .col(col), .vsync(vsync), .hsync(hsync));
    pattern_gen screen(.color(color), .valid(valid), .row(row), .col(col), .rgb(rgb));

    // Register every VGA output so the pins change on each pixel clock.
    always_ff @(posedge pixclk) begin
        RGB   <= rgb;
        HSYNC <= ~hsync;
        VSYNC <= ~vsync;
    end

endmodule
