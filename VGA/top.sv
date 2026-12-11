module top (
    input logic clk,
    input logic enc_a,
    input logic enc_b,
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

    logic [5:0] rgb_next;           // combinational pixel color for this (row, col)
    logic       hsync_next, vsync_next;

    vga myvga(.pixclk(pixclk), .valid(valid), .row(row), .col(col), .vsync(vsync_next), .hsync(hsync_next));
    pattern_gen screen(.color(color), .valid(valid), .row(row), .col(col), .rgb(rgb_next));
    encoder enc(.clk(pixclk), .a_raw(enc_a), .b_raw(enc_b), .color(color));

    // Register every VGA output so the pins change once, cleanly, on each pixel
    // clock. Without this the pins show the color logic while it is still
    // settling, which shows up as streaks on screen. The syncs get the same
    // 1-clock delay as the color, so the image stays lined up.
    always_ff @(posedge pixclk) begin
        rgb   <= rgb_next;
        HSYNC <= hsync_next;
        VSYNC <= vsync_next;
    end

endmodule