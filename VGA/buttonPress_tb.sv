// Self-checking testbench for buttonPress.
// Uses a tiny CLK_HZ so the debounce time is a few clocks:
// CLK_HZ = 2000, DEBOUNCE_MS = 5 -> 2000/1000*5 = 10 clocks.
`timescale 1ns/1ps

module buttonPress_tb;

    logic clk = 0;
    logic btn = 1;           // idle high (pull-up)
    logic pressed;
    int   pulses = 0;
    int   errors = 0;

    buttonPress #(.CLK_HZ(2000), .DEBOUNCE_MS(5)) dut (
        .clk(clk), .btn_raw(btn), .pressed(pressed));

    always #5 clk = ~clk;

    // Count every clock where pressed is high.
    always @(posedge clk)
        if (pressed) pulses++;

    task automatic check(input string name, input int expected);
        if (pulses == expected)
            $display("PASS: %s (pulses = %0d)", name, pulses);
        else begin
            $display("FAIL: %s (pulses = %0d, expected %0d)", name, pulses, expected);
            errors++;
        end
    endtask

    initial begin
        $dumpvars(0, buttonPress_tb);
        repeat (30) @(posedge clk);
        check("no pulse while idle", 0);

        // A bouncy press: chatter shorter than the debounce time, then held.
        repeat (3) begin
            btn = 0; repeat (2) @(posedge clk);
            btn = 1; repeat (2) @(posedge clk);
        end
        btn = 0; repeat (40) @(posedge clk);
        check("bouncy press gives exactly one pulse", 1);

        // Holding the button must not repeat.
        repeat (100) @(posedge clk);
        check("holding gives no extra pulses", 1);

        // A bouncy release must not count as a press.
        repeat (3) begin
            btn = 1; repeat (2) @(posedge clk);
            btn = 0; repeat (2) @(posedge clk);
        end
        btn = 1; repeat (40) @(posedge clk);
        check("release gives no pulse", 1);

        // A glitch shorter than the debounce time is ignored.
        btn = 0; repeat (3) @(posedge clk);
        btn = 1; repeat (40) @(posedge clk);
        check("short glitch ignored", 1);

        // A second real press.
        btn = 0; repeat (40) @(posedge clk);
        btn = 1; repeat (40) @(posedge clk);
        check("second press gives a second pulse", 2);

        if (errors == 0) $display("ALL TESTS PASSED");
        else             $display("%0d TEST(S) FAILED", errors);
        $finish;
    end

endmodule
