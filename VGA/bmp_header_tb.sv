// Self-checking testbench for bmp_header.
// The first 54 bytes are copied from tools/sd_prepare.py's bmp_header()
// output; the palette is recomputed here with a multiply (v * 85), a
// different method from the module's bit repetition.
`timescale 1ns/1ps

module bmp_header_tb;

    logic [8:0] offset = 0;
    logic [7:0] data;
    int errors = 0;

    bmp_header dut (.offset(offset), .data(data));

    // Bytes 0..53 as printed by sd_prepare.bmp_header().
    logic [7:0] fixedPart [0:53] = '{
        8'h42, 8'h4D, 8'hF6, 8'hA9, 8'h00, 8'h00, 8'h00, 8'h00, 8'h00, 8'h00,
        8'h36, 8'h01, 8'h00, 8'h00, 8'h28, 8'h00, 8'h00, 8'h00, 8'hF0, 8'h00,
        8'h00, 8'h00, 8'hB4, 8'h00, 8'h00, 8'h00, 8'h01, 8'h00, 8'h08, 8'h00,
        8'h00, 8'h00, 8'h00, 8'h00, 8'hC0, 8'hA8, 8'h00, 8'h00, 8'h13, 8'h0B,
        8'h00, 8'h00, 8'h13, 8'h0B, 8'h00, 8'h00, 8'h40, 8'h00, 8'h00, 8'h00,
        8'h00, 8'h00, 8'h00, 8'h00};

    function automatic logic [7:0] expected(input int i);
        int e, c;
        if (i < 54) return fixedPart[i];
        e = (i - 54) / 4;            // palette entry = color RRGGBB
        c = (i - 54) % 4;            // 0 blue, 1 green, 2 red, 3 reserved
        case (c)
            0: return 8'((e & 3) * 85);
            1: return 8'(((e >> 2) & 3) * 85);
            2: return 8'(((e >> 4) & 3) * 85);
            default: return 8'h00;
        endcase
    endfunction

    initial begin
        int bad;
        $dumpvars(0, bmp_header_tb);
        bad = 0;
        for (int i = 0; i < 310; i++) begin
            offset = 9'(i);
            #1;
            if (data !== expected(i)) begin
                if (bad < 5) $display("      byte %0d: got %h, want %h", i, data, expected(i));
                bad++;
            end
        end
        if (bad == 0) $display("PASS: all 310 header bytes match sd_prepare.py");
        else begin $display("FAIL: %0d header bytes differ", bad); errors++; end

        // Spot checks that a person can verify by eye.
        offset = 9'd54 + 9'd4 * 9'd63; #1;   // color 63 = white: blue byte
        if (data == 8'hFF) $display("PASS: palette entry 63 (white) blue = FF");
        else begin $display("FAIL: palette entry 63 blue = %h", data); errors++; end
        offset = 9'd54 + 9'd4 * 9'd48 + 9'd2; #1;   // color 0b110000 = red: red byte
        if (data == 8'hFF) $display("PASS: palette entry 48 (pure red) red = FF");
        else begin $display("FAIL: palette entry 48 red = %h", data); errors++; end

        if (errors == 0) $display("ALL TESTS PASSED");
        else             $display("%0d TEST(S) FAILED", errors);
        $finish;
    end

endmodule
