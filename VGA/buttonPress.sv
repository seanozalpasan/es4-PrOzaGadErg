/*
//---------------------------------------------
// File: buttonPress.sv
// Author: Steven and Reid
// Description: This handles the logic for when the rotary encoder
//              button is pressed. The button is debounced in
//              rotaryEncoder.sv.
//---------------------------------------------
*/

// One push button -> a single 1-clock pressed pulse per press.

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

    // 3. Pulse on the 1 to 0 transition (the moment of the press).
    logic clean_prev = 1'b1;
    always_ff @(posedge clk)
        clean_prev <= clean;

    assign pressed = clean_prev & ~clean;

endmodule
