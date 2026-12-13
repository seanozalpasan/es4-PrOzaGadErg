// Self-checking testbench for canvas_clearer. Fast: a stand-in host port
// acknowledges each write after 1..8 clocks and records which pixels it got.
`timescale 1ns/1ps

module canvas_clearer_tb;

    localparam int W = 240, H = 180;
    logic clk = 0, rst = 1, start = 0;
    logic busy, done, pixReq, pixAck = 0;
    logic [7:0] pixX, pixY;
    int errors = 0;

    canvas_clearer #(.WIDTH(W), .HEIGHT(H)) dut (.*);

    always #5 clk = ~clk;

    // stand-in canvas: counts writes per pixel
    int hits [0:W-1][0:H-1];
    int writes = 0, outside = 0, doneN = 0, overlap = 0;
    logic inFlight = 0;
    always @(posedge clk) begin
        if (done) doneN++;
        if (pixReq) begin
            int x, y;
            if (inFlight) overlap++;
            x = pixX; y = pixY;
            if (x >= W || y >= H) outside++;
            else hits[x][y]++;
            writes++;
            inFlight = 1;
            fork begin
                repeat (1 + writes % 8) @(posedge clk);
                #1 pixAck = 1;
                @(posedge clk);
                #1 pixAck = 0;
                inFlight = 0;
            end join_none
        end
    end

    task automatic check(input string name, input logic ok);
        if (ok) $display("PASS: %s", name);
        else begin $display("FAIL: %s", name); errors++; end
    endtask

    task automatic runClear();
        for (int x = 0; x < W; x++) for (int y = 0; y < H; y++) hits[x][y] = 0;
        writes = 0; doneN = 0;
        @(negedge clk) start = 1;
        @(negedge clk) start = 0;
        while (busy) @(posedge clk);
        repeat (20) @(posedge clk);
    endtask

    initial begin
        int bad;
        repeat (3) @(posedge clk);
        rst = 0;
        check("idle after rst", !busy);

        runClear();
        bad = 0;
        for (int x = 0; x < W; x++) for (int y = 0; y < H; y++) if (hits[x][y] != 1) bad++;
        check($sformatf("every pixel written exactly once (%0d writes)", writes), bad == 0 && writes == W * H);
        check("no writes outside the canvas, one at a time", outside == 0 && overlap == 0);
        check("done pulses once, then idle", doneN == 1 && !busy);

        // start while busy is ignored (no restart)
        for (int x = 0; x < W; x++) for (int y = 0; y < H; y++) hits[x][y] = 0;
        writes = 0; doneN = 0;
        @(negedge clk) start = 1; @(negedge clk) start = 0;
        repeat (500) @(posedge clk);
        @(negedge clk) start = 1; @(negedge clk) start = 0;
        while (busy) @(posedge clk);
        repeat (20) @(posedge clk);
        check("second start while busy ignored", writes == W * H && doneN == 1);

        if (errors == 0) $display("ALL TESTS PASSED");
        else             $display("%0d TEST(S) FAILED", errors);
        $finish;
    end

endmodule
