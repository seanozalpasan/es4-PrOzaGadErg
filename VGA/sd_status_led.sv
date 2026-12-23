/*
//---------------------------------------------
// File:    sd_status_led.sv
// Author:  Sean and Claude
// Description: shows the status of the SD card on the onboard RGB LED. 
                Blue means busy, green means ready, and red blinks mean an error,
                where the number of blinks is the error code.
//---------------------------------------------
*/

//   blue       : initializing, or busy saving/loading
//   green      : ready
//   red blinks : error, number of blinks = errCode (codes 1-10 are listed in
//                sd_controller.sv and fat32_locator.sv, 11 is set in top.sv)
// The outputs are on/off levels; top.sv drives the LED pins with SB_RGBA_DRV.

module sd_status_led #(
    parameter int CLK_HZ       = 25_175_000,
    parameter int BLINK_ON_MS  = 200,
    parameter int BLINK_OFF_MS = 300,
    parameter int PAUSE_MS     = 1_500    // dark gap between groups of blinks
) (
    input  logic       clk,
    input  logic       rst,
    input  logic       ready,
    input  logic [3:0] errCode,     // 0 = no error
    output logic       red,
    output logic       green,
    output logic       blue
);

    // 1 ms tick, so the blink lengths below are counted in ms.
    localparam int CLKS_PER_MS = CLK_HZ / 1000;
    localparam int TICK_WIDTH  = $clog2(CLKS_PER_MS);
    localparam int MS_WIDTH    = $clog2(PAUSE_MS + BLINK_ON_MS + BLINK_OFF_MS + 1);

    logic [TICK_WIDTH-1:0] tickCnt;
    logic                  msTick;
    assign msTick = (tickCnt == TICK_WIDTH'(CLKS_PER_MS - 1));

    always_ff @(posedge clk) begin
        if (rst || msTick) tickCnt <= '0;
        else               tickCnt <= tickCnt + 1'b1;
    end

    // Blink pattern: PAUSE, then errCode x (ON, OFF), repeating. A new errCode
    // restarts it at the pause, so the first group always has the full count.
    logic [MS_WIDTH-1:0] phaseMs;     // ms spent in the current phase
    logic                inPause;
    logic                ledOn;       // in an ON part of a blink
    logic [3:0]          blinksDone;
    logic [3:0]          prevErr;

    always_ff @(posedge clk) begin
        if (rst || errCode != prevErr) begin
            phaseMs    <= '0;
            inPause    <= 1'b1;
            ledOn      <= 1'b0;
            blinksDone <= '0;
            prevErr    <= errCode;
        end else if (msTick) begin
            phaseMs <= phaseMs + 1'b1;
            if (inPause) begin
                if (phaseMs == MS_WIDTH'(PAUSE_MS - 1)) begin
                    phaseMs    <= '0;
                    inPause    <= 1'b0;
                    ledOn      <= 1'b1;
                    blinksDone <= '0;
                end
            end else if (ledOn) begin
                if (phaseMs == MS_WIDTH'(BLINK_ON_MS - 1)) begin
                    phaseMs <= '0;
                    ledOn   <= 1'b0;
                end
            end else begin
                if (phaseMs == MS_WIDTH'(BLINK_OFF_MS - 1)) begin
                    phaseMs <= '0;
                    if (blinksDone + 4'd1 == errCode) inPause <= 1'b1;
                    else begin
                        blinksDone <= blinksDone + 4'd1;
                        ledOn      <= 1'b1;
                    end
                end
            end
        end
    end

    always_comb begin
        green = ready;
        blue  = !ready && (errCode == 4'd0);
        red   = !ready && (errCode != 4'd0) && ledOn && !inPause;
    end

endmodule
