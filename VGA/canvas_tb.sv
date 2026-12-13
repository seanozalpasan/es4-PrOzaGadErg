// Self-checking testbench for canvas (step 1 baseline: white + live brush).
// Checks the fast, pipelined brush test against the original formula
//   (cursorX - col/2)^2 + (cursorY - row/2)^2 < (thiccness + 1)^2
// for several cursor positions (center, all four edges) and every thickness,
// sweeping every screen pixel in a window around the cursor.
`timescale 1ns/1ps

module canvas_tb;

    localparam logic [5:0] WHITE = 6'b111111;
    localparam logic [5:0] BRUSH = 6'b110100;

    logic       clk = 0;
    logic [9:0] rowc, colc, cursorX, cursorY;
    logic [2:0] thiccness;
    logic [5:0] rgbc;
    int errors = 0, checks = 0;

    canvas #(.LATENCY(1)) dut (.clk(clk), .file(2'd0), .rowc(rowc), .colc(colc),
        .color(BRUSH), .cursorX(cursorX), .cursorY(cursorY),
        .thiccness(thiccness), .rgbc(rgbc));

    always #5 clk = ~clk;

    // The original (slow) brush test, used as the reference.
    function automatic logic refInBrush(int cx, int cy, int r, int c, int t);
        int dx = cx - c / 2;
        int dy = cy - r / 2;
        return (dx * dx + dy * dy) < (t + 1) * (t + 1);
    endfunction

    // Present one pixel, wait LATENCY = 1 clock, check the answer.
    task automatic checkPixel(int cx, int cy, int t, int r, int c);
        logic [5:0] expected;
        cursorX = 10'(cx); cursorY = 10'(cy); thiccness = 3'(t);
        rowc = 10'(r);     colc = 10'(c);
        @(posedge clk); #1;
        expected = refInBrush(cx, cy, r, c, t) ? BRUSH : WHITE;
        checks++;
        if (rgbc !== expected) begin
            if (errors < 10)
                $display("FAIL: cursor(%0d,%0d) thicc %0d pixel(r%0d,c%0d): got %b, expected %b",
                         cx, cy, t, r, c, rgbc, expected);
            errors++;
        end
    endtask

    int cxs[5] = '{120, 0, 239, 5, 230};
    int cys[5] = '{ 90, 0, 179, 175, 3};

    initial begin
        $dumpvars(0, canvas_tb);
        for (int p = 0; p < 5; p++)
            for (int t = 0; t < 8; t++)
                // window of +/-12 grid cells around the cursor, in screen pixels
                for (int r = 2 * cys[p] - 24; r <= 2 * cys[p] + 24; r++)
                    for (int c = 2 * cxs[p] - 24; c <= 2 * cxs[p] + 24; c++)
                        if (r >= 0 && r < 360 && c >= 0 && c < 480)
                            checkPixel(cxs[p], cys[p], t, r, c);

        if (errors == 0) begin
            $display("PASS: brush matches reference formula (%0d pixels checked)", checks);
            $display("ALL TESTS PASSED");
        end else
            $display("FAIL: %0d of %0d pixels wrong", errors, checks);
        $finish;
    end

endmodule
