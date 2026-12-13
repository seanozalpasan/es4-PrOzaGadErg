// Self-checking testbench for canvas (step 2: SPRAM canvas, 3 save files).
//
// The testbench plays the VGA beam (800 x 525 clocks per frame) and keeps
// its own model of the three files (`model`). For each scenario it sets the
// file/cursor/thickness/color, runs one frame to let the brush paint, then
// runs a second frame comparing EVERY canvas pixel (480 x 360) with the model.
// That checks the drawing, the white default, pixel alignment (an off-by-one
// in the pipeline would fail at every brush edge), and that files don't leak
// into each other.
//
// SPRAM contents are undefined at power-up (step 3 adds a clear), so the
// testbench zeroes the simulated SPRAM first; zero means white.
`timescale 1ns/1ps

module canvas_tb;

    localparam logic [5:0] WHITE = 6'b111111;

    logic       clk = 0;
    logic [9:0] row = 0, col = 0, cursorX, cursorY;
    logic [1:0] file;
    logic [2:0] thiccness;
    logic [5:0] color, rgbc;
    int errors = 0;

    canvas dut (.clk(clk), .file(file), .row(row), .col(col), .color(color),
        .cursorX(cursorX), .cursorY(cursorY), .thiccness(thiccness), .rgbc(rgbc));

    always #5 clk = ~clk;

    // What each file should contain: model[file][gy][gx].
    logic [5:0] model [0:2][0:179][0:239];

    // Paint the brush into the model, the way the original formula defines it.
    task automatic stamp(int f, int cx, int cy, int t, logic [5:0] c);
        for (int gy = 0; gy < 180; gy++)
            for (int gx = 0; gx < 240; gx++)
                if ((cx - gx) * (cx - gx) + (cy - gy) * (cy - gy) < (t + 1) * (t + 1))
                    model[f][gy][gx] = c;
    endtask

    // Run one full frame. The beam counters change just after each rising
    // edge, like vga.sv; rgbc is checked just before the next rising edge.
    task automatic runFrame(input bit check, input int f, input string name);
        int bad = 0;
        for (int r = 0; r < 525; r++)
            for (int c = 0; c < 800; c++) begin
                @(posedge clk); #1;
                row = 10'(r); col = 10'(c);
                #7;
                if (check && r < 360 && c >= 80 && c < 560)
                    if (rgbc !== model[f][r / 2][(c - 80) / 2]) begin
                        if (bad < 5)
                            $display("  mismatch file %0d screen(r%0d,c%0d): got %b, expected %b",
                                     f, r, c, rgbc, model[f][r / 2][(c - 80) / 2]);
                        bad++;
                    end
            end
        if (check) begin
            if (bad == 0) $display("PASS: %s", name);
            else begin
                $display("FAIL: %s (%0d pixels wrong)", name, bad);
                errors++;
            end
        end
    endtask

    // Set the controls (between frames, like a person turning knobs),
    // let the brush paint for a frame, update the model, then check a frame.
    task automatic scenario(int f, int cx, int cy, int t, logic [5:0] c, input string name);
        file = 2'(f); cursorX = 10'(cx); cursorY = 10'(cy); thiccness = 3'(t); color = c;
        runFrame(0, f, "");
        stamp(f, cx, cy, t, c);
        runFrame(1, f, name);
    endtask

    initial begin
        $dumpvars(0, canvas_tb);
        for (int b = 0; b < 4; b++)
            for (int i = 0; i < 16384; i++)
                case (b)
                    0: dut.bank[0].spram.mem[i] = 16'h0000;
                    1: dut.bank[1].spram.mem[i] = 16'h0000;
                    2: dut.bank[2].spram.mem[i] = 16'h0000;
                    3: dut.bank[3].spram.mem[i] = 16'h0000;
                endcase
        for (int f = 0; f < 3; f++)
            for (int gy = 0; gy < 180; gy++)
                for (int gx = 0; gx < 240; gx++)
                    model[f][gy][gx] = WHITE;

        scenario(0,  60,  45, 3, 6'b110000, "file 0: red dot (r4) on white");
        scenario(0,  61,  45, 3, 6'b110000, "file 0: moved 1 right, stroke kept");
        scenario(1, 200, 150, 7, 6'b001100, "file 1: green dot (r8), file 0's dot NOT here");
        scenario(0, 120,  90, 0, 6'b000011, "file 0: back again, old dots kept + new blue dot");
        scenario(2,   0,   0, 7, 6'b101010, "file 2: top-left corner, clipped at edges");
        scenario(2, 239, 179, 7, 6'b010101, "file 2: bottom-right corner (last word of file 2)");
        scenario(1, 200, 150, 7, 6'b001100, "file 1: unchanged by files 0 and 2");
        scenario(0, 239,   0, 4, 6'b111111, "file 0: white pen paints white");

        if (errors == 0) $display("ALL TESTS PASSED");
        else             $display("%0d TEST(S) FAILED", errors);
        $finish;
    end

endmodule
