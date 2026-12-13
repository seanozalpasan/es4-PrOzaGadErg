// Self-checking testbench for canvas (SPRAM canvas, 3 save files, clear sweep,
// host port for the SD card).
//
// The testbench plays the VGA beam (800 x 525 clocks per frame) and keeps
// its own model of the three files (`model`). For each scenario it sets the
// file/cursor/thickness/color, runs one frame to let the brush paint, then
// runs a second frame comparing EVERY canvas pixel (480 x 360) with the model.
// That checks the drawing, the white default, pixel alignment (an off-by-one
// in the pipeline would fail at every brush edge), and that files don't leak
// into each other.
//
// Real SPRAM holds random data at power-up, so the testbench fills the
// simulated SPRAM with random words first. The clear sweep must turn all
// three files white; a later rst must wipe existing drawings too.
`timescale 1ns/1ps

module canvas_tb;

    localparam logic [5:0] WHITE = 6'b111111;
    localparam int CLEAR_CLKS = 16384;   // one word per clock, 4 blocks in parallel

    logic       clk = 0;
    logic       rst = 0;
    logic [9:0] row = 0, col = 0, cursorX, cursorY;
    logic [1:0] file;
    logic [2:0] thiccness;
    logic [5:0] color, rgbc;
    int errors = 0;

    logic       hostReq = 0, hostWe = 0, hostAck;
    logic [1:0] hostFile = 0;
    logic [7:0] hostX = 0, hostY = 0;
    logic [5:0] hostWdata = 0, hostRdata;
    logic       penDown = 1;

    canvas dut (.clk(clk), .rst(rst), .file(file), .row(row), .col(col), .color(color),
        .cursorX(cursorX), .cursorY(cursorY), .thiccness(thiccness), .penDown(penDown), .rgbc(rgbc),
        .hostReq(hostReq), .hostWe(hostWe), .hostFile(hostFile), .hostX(hostX),
        .hostY(hostY), .hostWdata(hostWdata), .hostAck(hostAck), .hostRdata(hostRdata));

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

    // ---------------- host port helpers ----------------
    int maxLatency = 0;

    // One host access; returns the read color. Fails the test on a timeout.
    task automatic hostAccess(input bit we, input int f, input int x, input int y,
                              input logic [5:0] c, output logic [5:0] got);
        int t;
        @(negedge clk);
        hostWe = we; hostFile = 2'(f); hostX = 8'(x); hostY = 8'(y); hostWdata = c;
        hostReq = 1;
        @(negedge clk);
        hostReq = 0;
        t = 1;
        while (!hostAck && t < 40_000) begin @(negedge clk); t++; end
        if (!hostAck) begin
            $display("FAIL: host access timed out");
            errors++;
        end
        if (t > maxLatency) maxLatency = t;
        got = hostRdata;
    endtask

    // Read n random pixels from all files and compare with the model.
    task automatic hostReadRandom(input int n, input string name);
        int bad;
        logic [5:0] got;
        bad = 0;
        for (int i = 0; i < n; i++) begin
            int f, x, y;
            f = $urandom % 3; x = $urandom % 240; y = $urandom % 180;
            hostAccess(0, f, x, y, 0, got);
            if (got !== model[f][y][x]) begin
                if (bad < 5) $display("  host read file %0d (%0d,%0d): got %b, expected %b",
                                      f, x, y, got, model[f][y][x]);
                bad++;
            end
        end
        if (bad == 0) $display("PASS: %s", name);
        else begin $display("FAIL: %s (%0d wrong)", name, bad); errors++; end
    endtask

    task automatic modelAllWhite();
        for (int f = 0; f < 3; f++)
            for (int gy = 0; gy < 180; gy++)
                for (int gx = 0; gx < 240; gx++)
                    model[f][gy][gx] = WHITE;
    endtask

    // Count clocks until the sweep is done; it must take CLEAR_CLKS (+1 margin).
    task automatic waitForClear(input string name);
        int clks = 0;
        while (dut.clearing) begin
            @(posedge clk); #1;
            clks++;
            if (clks > CLEAR_CLKS + 1) break;
        end
        if (!dut.clearing && clks >= CLEAR_CLKS - 1 && clks <= CLEAR_CLKS + 1)
            $display("PASS: %s (%0d clocks)", name, clks);
        else begin
            $display("FAIL: %s (clearing=%b after %0d clocks)", name, dut.clearing, clks);
            errors++;
        end
    endtask

    initial begin
        $dumpvars(0, canvas_tb);
        // Power-up: random SPRAM contents (written at t = 0, before any clock).
        for (int i = 0; i < 16384; i++) begin
            dut.bank[0].spram.mem[i] = 16'($urandom);
            dut.bank[1].spram.mem[i] = 16'($urandom);
            dut.bank[2].spram.mem[i] = 16'($urandom);
            dut.bank[3].spram.mem[i] = 16'($urandom);
        end
        modelAllWhite();

        // The sweep runs on its own after configuration (no rst needed).
        waitForClear("power-up sweep finishes in 16,384 clocks");
        // The scenarios below each check a whole canvas, so they also show the
        // random data is gone from every file.
        scenario(0,  60,  45, 3, 6'b110000, "file 0: red dot (r4) on white");
        scenario(0,  61,  45, 3, 6'b110000, "file 0: moved 1 right, stroke kept");
        scenario(1, 200, 150, 7, 6'b001100, "file 1: green dot (r8), file 0's dot NOT here");
        scenario(0, 120,  90, 0, 6'b000011, "file 0: back again, old dots kept + new blue dot");
        scenario(2,   0,   0, 7, 6'b101010, "file 2: top-left corner, clipped at edges");
        scenario(2, 239, 179, 7, 6'b010101, "file 2: bottom-right corner (last word of file 2)");
        scenario(1, 200, 150, 7, 6'b001100, "file 1: unchanged by files 0 and 2");
        scenario(0, 239,   0, 4, 6'b111111, "file 0: white pen paints white");

        // ---- host port ----
        // Reads while the beam runs (the canvas's phases come from the beam).
        fork
            runFrame(0, 0, "");
            begin
                logic [5:0] got;
                int bad;
                hostReadRandom(1500, "host reads: 1500 random pixels of all files match");
                // Every pixel of file 0's first brush dot, both odd and even x.
                bad = 0;
                for (int y = 40; y < 51; y++)
                    for (int x = 55; x < 67; x++) begin
                        hostAccess(0, 0, x, y, 0, got);
                        if (got !== model[0][y][x]) bad++;
                    end
                if (bad == 0) $display("PASS: host reads: brush stroke pixels (odd and even x)");
                else begin $display("FAIL: host reads of the stroke (%0d wrong)", bad); errors++; end
            end
        join
        if (maxLatency <= 12) $display("PASS: host latency <= 12 clocks (max %0d)", maxLatency);
        else begin $display("FAIL: host latency %0d clocks", maxLatency); errors++; end

        // Writes into file 1 (not displayed, brush off-screen) while the
        // beam shows file 0: a 21x20 block of all colors, odd and even x.
        file = 2'd0; cursorX = 10'd1000; cursorY = 10'd1000;   // brush outside the canvas
        fork
            runFrame(0, 0, "");
            begin
                logic [5:0] got;
                for (int y = 20; y < 40; y++)
                    for (int x = 100; x < 121; x++) begin
                        hostAccess(1, 1, x, y, 6'(x * 3 + y), got);
                        model[1][y][x] = 6'(x * 3 + y);
                    end
            end
        join
        file = 2'd1;
        runFrame(0, 1, "");      // fileQ switches at the frame start
        runFrame(1, 1, "host writes into file 1: block correct, neighbor pixels untouched");

        // Host writes into the displayed file WHILE the brush paints there.
        cursorX = 10'd30; cursorY = 10'd150; thiccness = 3'd5; color = 6'b110011;
        fork
            runFrame(0, 1, "");
            begin
                logic [5:0] got;
                for (int x = 0; x < 240; x++) begin
                    hostAccess(1, 1, x, 100, 6'b000000, got);   // black line at gy 100
                    model[1][100][x] = 6'b000000;
                end
            end
        join
        stamp(1, 30, 150, 5, 6'b110011);
        runFrame(1, 1, "host writes + brush in the same file at the same time: both land");
        // (The host port needs the beam running: its slot comes from the column.)
        fork
            runFrame(0, 1, "");
            hostReadRandom(500, "host reads after mixed writes match");
        join

        // Pen up: the brush sits on file 1 but must not paint.
        penDown = 0;
        cursorX = 10'd200; cursorY = 10'd30; thiccness = 3'd7; color = 6'b000011;
        runFrame(0, 1, "");
        runFrame(1, 1, "pen up: the brush paints nothing (model unchanged)");
        penDown = 1;
        cursorX = 10'd1000; cursorY = 10'd1000;

        // A request during the clear sweep waits for it, then reads white.
        begin
            logic [5:0] got;
            @(posedge clk); #1 rst = 1;
            @(posedge clk); #1 rst = 0;
            fork
                runFrame(0, 1, "");
                begin
                    hostAccess(0, 1, 100, 20, 0, got);   // was written above
                    if (!dut.clearing && got === WHITE)
                        $display("PASS: host read during the clear sweep waits, then reads white");
                    else begin
                        $display("FAIL: host read during the sweep (clearing=%b, got %b)", dut.clearing, got);
                        errors++;
                    end
                end
            join
            modelAllWhite();
        end

        // rst in the middle of use (e.g. the PLL losing lock) wipes all files.
        @(posedge clk); #1 rst = 1;
        @(posedge clk); #1 rst = 0;
        waitForClear("rst restarts the sweep");
        modelAllWhite();
        scenario(0, 10, 10, 0, 6'b000000, "after rst: file 0 white except new dot");
        scenario(1, 10, 10, 0, 6'b000000, "after rst: file 1 white except new dot");
        scenario(2, 10, 10, 0, 6'b000000, "after rst: file 2 white except new dot");

        if (errors == 0) $display("ALL TESTS PASSED");
        else             $display("%0d TEST(S) FAILED", errors);
        $finish;
    end

endmodule
