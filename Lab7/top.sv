module top (
    input logic clk,
    output logic [5:0] rgb,
    output logic HSYNC,
    output logic VSYNC
);

    logic pixclk;

    mypll pll(.clock_in(clk), .clock_out(pixclk));

    logic valid;
    logic [9:0] row;
    logic [9:0] col;
    logic [5:0] color;

    logic[29:0] counter;

    always_ff @(posedge pixclk) begin
        counter = counter + 26'd1;
        color = counter[27:22];
    end

    vga myvga(.pixclk(pixclk), .valid(valid), .row(row), .col(col), .vsync(VSYNC), .hsync(HSYNC));
    pattern_gen screen(.color(color), .valid(valid), .row(row), .col(col), .rgb(rgb));

endmodule
