// Self-checking testbench for hud.sv.
// Sweeps every pixel of the HUD strip for several selected colors and compares
// against a straightforward reference model written with / and % (fine in
// simulation, too slow for hardware, which is why hud.sv avoids them).
`timescale 1ns/1ps
module hud_tb;

    localparam int HUD_X0 = 124, HUD_Y0 = 374, CELL = 24, MARGIN = 2, GROUP_PITCH = 100;

    logic [9:0] rowh, colh;
    logic [5:0] color, rgbh;
    int errors = 0;

    hud dut(.rowh(rowh), .colh(colh), .color(color), .rgbh(rgbh));

    // Reference: what color should pixel (r, c) be when `sel` is selected?
    function automatic logic [5:0] expected(int r, int c, int sel);
        int x, y, g, gx, col_i, row_i, sx, sy, idx;
        x = c - HUD_X0;
        y = r - HUD_Y0;
        if (x < 0 || y < 0 || y >= 4 * CELL) return 6'd0;
        g  = x / GROUP_PITCH;
        gx = x % GROUP_PITCH;
        if (g > 3 || gx >= 4 * CELL) return 6'd0;
        col_i = gx / CELL;  sx = gx % CELL;
        row_i = y  / CELL;  sy = y  % CELL;
        idx = g * 16 + row_i * 4 + col_i;
        if (sx >= MARGIN && sx < CELL - MARGIN && sy >= MARGIN && sy < CELL - MARGIN)
            return 6'(idx);
        if (idx == sel && (sx == 0 || sx == CELL - 1 || sy == 0 || sy == CELL - 1))
            return 6'b111111;
        return 6'd0;
    endfunction

    task automatic sweep(int sel);
        int errs_at_start = errors;
        color = 6'(sel);
        // Sweep the HUD strip of the screen (rows 360-479), all visible columns.
        for (int r = 360; r < 480; r++)
            for (int c = 0; c < 640; c++) begin
                rowh = 10'(r); colh = 10'(c);
                #1;
                if (rgbh !== expected(r, c, sel)) begin
                    if (errors < 10)
                        $display("  mismatch sel=%0d r=%0d c=%0d got=%b exp=%b",
                                 sel, r, c, rgbh, expected(r, c, sel));
                    errors++;
                end
            end
        $display("%s: selected color %0d", (errors == errs_at_start) ? "PASS" : "FAIL", sel);
    endtask

    initial begin
        $dumpvars(0, hud_tb);
        // Corners of each group, plus a couple in the middle.
        sweep(0);  sweep(3);  sweep(12); sweep(15);
        sweep(21); sweep(42); sweep(48); sweep(63);
        if (errors == 0) $display("ALL TESTS PASSED");
        else             $display("%0d ERRORS", errors);
        $finish;
    end

endmodule
