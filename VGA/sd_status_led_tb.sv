// Self-checking testbench for sd_status_led.
// CLK_HZ = 10_000 -> 10 clocks per ms. Short blinks: ON 2 ms, OFF 3 ms, PAUSE 10 ms.
// One error-N pattern cycle = PAUSE + N * (ON + OFF) ms.
`timescale 1ns/1ps

module sd_status_led_tb;

    localparam int CLKS_PER_MS = 10;
    localparam int ON_MS = 2, OFF_MS = 3, PAUSE_MS = 10;

    logic clk = 0;
    logic rst = 1;
    logic ready = 0;
    logic [3:0] errCode = 0;
    logic red, green, blue;
    int   errors = 0;

    sd_status_led #(.CLK_HZ(CLKS_PER_MS * 1000), .BLINK_ON_MS(ON_MS),
                    .BLINK_OFF_MS(OFF_MS), .PAUSE_MS(PAUSE_MS)) dut (
        .clk(clk), .rst(rst), .ready(ready), .errCode(errCode),
        .red(red), .green(green), .blue(blue));

    always #5 clk = ~clk;

    // Count red blinks and measure how long each one stays on.
    int redRises = 0, redOnClks = 0, maxOn = 0, minOn = 1_000_000;
    logic redPrev = 0;
    always @(posedge clk) begin
        #1;
        if (red && !redPrev) begin redRises++; redOnClks = 0; end
        if (red) redOnClks++;
        if (!red && redPrev) begin
            if (redOnClks > maxOn) maxOn = redOnClks;
            if (redOnClks < minOn) minOn = redOnClks;
        end
        redPrev = red;
    end

    task automatic check(input string name, input logic ok);
        if (ok) $display("PASS: %s", name);
        else begin
            $display("FAIL: %s", name);
            errors++;
        end
    endtask

    task automatic waitMs(input int ms);
        repeat (ms * CLKS_PER_MS) @(posedge clk);
        #2;
    endtask

    // Hold an error code for 2 full pattern cycles and count blinks.
    task automatic blinkTest(input logic [3:0] code);
        int cycleMs;
        cycleMs = PAUSE_MS + code * (ON_MS + OFF_MS);
        @(negedge clk);
        errCode = code;
        redRises = 0; maxOn = 0; minOn = 1_000_000;
        waitMs(2 * cycleMs);
        check($sformatf("error %0d: %0d blinks in 2 cycles (want %0d)", code, redRises, 2 * code),
              redRises == 2 * code);
        check($sformatf("error %0d: each blink lasts %0d ms", code, ON_MS),
              minOn == ON_MS * CLKS_PER_MS && maxOn == ON_MS * CLKS_PER_MS);
        check($sformatf("error %0d: never green or blue", code), !green && !blue);
    endtask

    initial begin
        $dumpvars(0, sd_status_led_tb);
        repeat (3) @(posedge clk);
        rst = 0;

        waitMs(30);
        check("initializing: blue only", blue && !green && !red && redRises == 0);

        blinkTest(4'd1);
        blinkTest(4'd3);
        blinkTest(4'd4);
        blinkTest(4'd7);

        @(negedge clk); errCode = 0; ready = 1;
        redRises = 0;
        waitMs(30);
        check("ready: green only, no red blinks", green && !blue && !red && redRises == 0);

        if (errors == 0) $display("ALL TESTS PASSED");
        else             $display("%0d TEST(S) FAILED", errors);
        $finish;
    end

endmodule
