// Self-checking testbench for hudLeftSide (combinational, so it just sweeps
// the left 80 columns of the screen and checks every pixel).
`timescale 1ns/1ps

module hudLeftSide_tb;

    logic [9:0] row, col;
    logic [3:0] selected;
    logic [4:0] numShown;
    logic [5:0] status, rgbl;
    int errors = 0;

    hudLeftSide dut (.rowl(row), .coll(col), .selected(selected), .numShown(numShown),
                     .status(status), .rgbl(rgbl));

    task automatic check(input string name, input logic ok);
        if (ok) $display("PASS: %s", name);
        else begin $display("FAIL: %s", name); errors++; end
    endtask

    // Expected icon at (row, col): -1 = none, else its slot index.
    function automatic int iconAt(input int r, input int c);
        int k, x;
        x = (c >= 6 && c < 38) ? 0 : (c >= 42 && c < 74) ? 1 : -1;
        if (x < 0 || r < 36) return -1;
        k = (r - 36) / 56;
        if (k > 7 || (r - 36) % 56 >= 32) return -1;
        return k * 2 + x;
    endfunction

    // Results of the last sweep (module-level: Icarus can't pass arrays to tasks).
    int lit [0:15];
    int strays, wrongColor;

    task automatic sweep();
        for (int i = 0; i < 16; i++) lit[i] = 0;
        strays = 0; wrongColor = 0;
        for (int r = 0; r < 480; r++)
            for (int c = 0; c < 80; c++) begin
                int ic;
                row = 10'(r); col = 10'(c); #1;
                ic = iconAt(r, c);
                if (r >= 8 && r < 24 && c >= 6 && c < 74) begin
                    if (rgbl !== status) wrongColor++;
                end else if (rgbl !== 6'd0) begin
                    if (ic < 0) strays++;
                    else begin
                        lit[ic]++;
                        if (ic == selected ? rgbl !== 6'(r + c) : rgbl !== 6'b111111) wrongColor++;
                    end
                end
            end
    endtask

    initial begin
        int same;

        selected = 4'd5; numShown = 5'd16; status = 6'b001100;
        sweep();
        // (The selected icon is left out: its rainbow is black where row+col wraps to 0.)
        same = 1;
        for (int i = 1; i < 16; i++) if (i != 5 && lit[i] != lit[0]) same = 0;
        check($sformatf("16 icons, the unselected ones identical (%0d lit px each)", lit[0]),
              same && lit[0] > 300 && lit[5] > 300);
        check("nothing drawn outside the icons and the status bar", strays == 0);
        check("status bar = status color; slot 6 rainbow; others white", wrongColor == 0);

        selected = 4'd15; status = 6'b110000;
        sweep();
        check("slot 16 selected (bottom right), red status bar", wrongColor == 0 && strays == 0);

        selected = 4'd1; numShown = 5'd3;
        sweep();
        same = 1;
        for (int i = 3; i < 16; i++) if (lit[i] != 0) same = 0;
        check("no card: only 3 icons", same && lit[0] > 0 && lit[2] > 0 && wrongColor == 0);

        if (errors == 0) $display("ALL TESTS PASSED");
        else             $display("%0d TEST(S) FAILED", errors);
        $finish;
    end

endmodule
