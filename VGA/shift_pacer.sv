/*
//---------------------------------------------
// File:    
// Author:  
// Description: 
//---------------------------------------------
*/

// Shake-To-Erase: paces the "drip" (shift-down) steps while the IMU is
// being shaken. Runs beside shake_detector and only reads its shake_level,
// so the tuned shake thresholds and fade-step rates are not touched.
//
//   shake_level 0 (still) : no steps
//   shake_level 1 (light) : LIGHT_PER_S steps per second
//   shake_level 2 (hard)  : HARD_PER_S steps per second
// The first step comes one period after the shaking is detected, like the
// fade steps. Each step makes canvas_eraser move a random half of the drawn
// pixels down one row.
//
// Timing: a 1 ms tick from a short prescaler, then a small millisecond
// counter, both compared with constants (a single 23-bit counter compared
// against a level-dependent period would be a long path at 25 MHz).

module shift_pacer #(
    parameter int CLK_HZ      = 25_175_000,
    parameter int LIGHT_PER_S = 5,     // drip steps per second, light shake
    parameter int HARD_PER_S  = 10     // drip steps per second, hard shake
) (
    input  logic       clk,
    input  logic       rst,
    input  logic [1:0] shakeLevel,     // from imu_top: 0 still, 1 light, 2 hard
    output logic       shiftStep       // 1-clk pulse: do one drip pass
);

    localparam int MS_CLKS  = CLK_HZ / 1000;
    localparam int MS_W     = $clog2(MS_CLKS);
    localparam int LIGHT_MS = 1000 / LIGHT_PER_S;
    localparam int HARD_MS  = 1000 / HARD_PER_S;
    localparam int PER_W    = $clog2(LIGHT_MS + 1);   // light is the longer period

    // 1 ms tick
    logic [MS_W-1:0] msDiv;
    logic            msTick;
    assign msTick = (msDiv == MS_W'(MS_CLKS - 1));
    always_ff @(posedge clk) begin
        if (rst || msTick) msDiv <= '0;
        else               msDiv <= msDiv + 1'b1;
    end

    // Milliseconds since the last step (or since the shaking started).
    logic [PER_W-1:0] msCnt;
    logic             due;
    assign due = (shakeLevel == 2'd2) ? (msCnt >= PER_W'(HARD_MS - 1))
                                      : (msCnt >= PER_W'(LIGHT_MS - 1));

    always_ff @(posedge clk) begin
        shiftStep <= 1'b0;
        if (rst || shakeLevel == 2'd0) begin
            msCnt <= '0;
        end else if (msTick) begin
            if (due) begin
                msCnt     <= '0;
                shiftStep <= 1'b1;
            end else begin
                msCnt <= msCnt + 1'b1;
            end
        end
    end

endmodule
