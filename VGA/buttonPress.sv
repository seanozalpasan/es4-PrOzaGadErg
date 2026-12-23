/*
//---------------------------------------------
// File: buttonPress.sv
// Author: Steven and Reid
// Description: This handles the logic for when the rotary encoder
//              button is pressed. The button is debounced in
//              rotaryEncoder.sv.
//---------------------------------------------
*/

// One push button -> a single 1-clock `pressed` pulse per press.
//
// Why not just use the button as a clock (always_ff @(negedge button))?
//   1. Bounce: the contacts chatter for a few ms, so one press would give
//      several edges and e.g. skip save files.
//   2. A button "clock" is unrelated to pixclk, so anything it drives can
//      change in the middle of a pixclk cycle. That signal feeds RAM
//      addresses, so a glitch could read or write the wrong canvas.
// So the button is treated like any other input: sampled on pixclk.
//
// Pipeline:  raw pin -> 2-FF synchronizer -> debounce -> falling-edge detect
// The buttons have pull-ups (see pins.pcf), so idle = 1 and pressed = 0.
// `debounce` lives in rotaryEncoder.sv and already assumes an idle-high input.

module buttonPress #(
    parameter int CLK_HZ      = 25_175_000,
    parameter int DEBOUNCE_MS = 10          // input must hold this long to count
) (
    input  logic clk,
    input  logic btn_raw,                   // async, active-low
    output logic pressed                    // 1 for exactly one clk per press
);

    localparam int DEBOUNCE_CLKS = CLK_HZ / 1000 * DEBOUNCE_MS;

    // 1. Bring the async pin into the clk domain (avoids metastability).
    logic [1:0] sync = 2'b11;
    always_ff @(posedge clk)
        sync <= {sync[0], btn_raw};

    // 2. Ignore contact bounce.
    logic clean;
    debounce #(.CLKS(DEBOUNCE_CLKS)) db (.clk(clk), .raw(sync[1]), .clean(clean));

    // 3. Pulse on the 1 -> 0 transition (the moment of the press).
    logic clean_prev = 1'b1;
    always_ff @(posedge clk)
        clean_prev <= clean;

    assign pressed = clean_prev & ~clean;

endmodule
