/*
//---------------------------------------------
// File: rotaryEncoder.sv 
// Author:  Reid
// Description: defines the debounce and rotaryEncoder module.
//              First, the rotary knobs are synchronized to the FPGA
//              clock then the rotary encoders have to be debounced
//              as there is a short delay when the encoder is
//              turning. The rotaryEncoder module then decodes
//              the direction while watching for illegal jumps.
//---------------------------------------------
*/

// EC11 rotary encoder -> 6-bit color index for the HUD picker.
//
// Pipeline:  raw pin -> 2-FF synchronizer -> debounce -> quadrature decode
//            -> 8-bit up/down counter -> color = counter >> SHIFT (6 bits, wraps)
//
// SHIFT = 2 : one click of the knob = one full A/B cycle = 4 transitions
//             (the common EC11 "20 detents / 20 pulses" part).
// SHIFT = 1 : use this if your EC11 gives 2 transitions per click
//             ("15 detents / 30 pulses" part). If one click moves the
//             highlight by the wrong amount, change this.
//
// If turning clockwise moves the highlight the wrong way, swap the A and B
// wires (or the two pins in the .pcf).

module debounce #(
    parameter int CLKS = 50_000          // ~2 ms at 25 MHz: input must hold this long
) (
    input  logic clk,
    input  logic raw,                    // already synchronized to clk
    output logic clean
);
    logic [$clog2(CLKS+1)-1:0] cnt = '0;
    logic stable = 1'b1;                 // idle level is high (pull-up)

    always_ff @(posedge clk) begin
        if (raw == stable) begin
            cnt <= '0;                   // nothing new, or it bounced back
        end else if (cnt == CLKS) begin
            stable <= raw;               // held a new level long enough: accept it
            cnt    <= '0;
        end else begin
            cnt <= cnt + 1'b1;
        end
    end

    assign clean = stable;
endmodule


module rotaryEncoder #(
    parameter int SHIFT = 2,
    parameter int DEBOUNCE_CLKS = 50_000
) (
    input  logic       clk,              // pixclk
    input  logic       a_raw,            // EC11 pin A (async, active pull-up)
    input  logic       b_raw,            // EC11 pin B
    output logic [9:0] out
);

    // 1. Synchronize the asynchronous knob signals into the pixclk domain.
    logic [1:0] a_sync = 2'b11, b_sync = 2'b11;
    always_ff @(posedge clk) begin
        a_sync <= {a_sync[0], a_raw};
        b_sync <= {b_sync[0], b_raw};
    end

    // 2. Remove contact bounce.
    logic a_db, b_db;
    debounce #(.CLKS(DEBOUNCE_CLKS)) db_a (.clk(clk), .raw(a_sync[1]), .clean(a_db));
    debounce #(.CLKS(DEBOUNCE_CLKS)) db_b (.clk(clk), .raw(b_sync[1]), .clean(b_db));

    // 3. Quadrature decode. {A,B} walks the Gray sequence 00->01->11->10->00
    //    one way and the reverse the other way.
    logic [1:0] ab = 2'b11, ab_prev = 2'b11;
    logic [10:0] count = 11'd0;

    always_ff @(posedge clk) begin
        ab      <= {a_db, b_db};
        ab_prev <= ab;
        if (ab != ab_prev) begin
            case ({ab_prev, ab})
                4'b00_01, 4'b01_11, 4'b11_10, 4'b10_00: count <= count + 8'd1;
                4'b00_10, 4'b10_11, 4'b11_01, 4'b01_00: count <= count - 8'd1;
                default: ;               // illegal jump: ignore
            endcase
        end
    end

    // 4. Pick the 6 bits above the "sub-click" bits. Wraps 63 <-> 0 for free.
    assign out = 10'(count >> SHIFT);

endmodule