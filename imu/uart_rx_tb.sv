// =============================================================================
// uart_rx_tb.sv : self-checking testbench for uart_rx
// -----------------------------------------------------------------------------
// Three copies of uart_rx listen to the same serial line, each on a different
// clock, so one run covers the clock rates the team might pick:
//     dut12 : 12 MHz      (Upduino 12 MHz oscillator / HSOSC divided by 4)
//     dut25 : 25.175 MHz  (VGA pixel clock from a PLL)
//     dut48 : 48 MHz      (raw HSOSC)
//
// Tests
//   1. Fixed patterns + 200 random bytes, sent back to back, exact baud
//   2. The same at sender baud error +2%, -2%, +3%, -3%
//   3. Bad stop bit -> framing_err, no rx_valid; the next byte still works
//   4. Short low glitch on an idle line -> no byte, no error
//
// Run (Icarus Verilog):
//   iverilog -g2012 -o uart_rx_tb.vvp uart_rx.sv uart_rx_tb.sv && vvp uart_rx_tb.vvp
// Prints PASS/FAIL per check and a summary line at the end.
// =============================================================================
`timescale 1ns / 1ps

module uart_rx_tb;

  localparam int BAUD = 115_200;

  // ---------------------------------------------------------------------------
  // Clocks
  // ---------------------------------------------------------------------------
  logic clk12 = 0, clk25 = 0, clk48 = 0;
  always #(1e9 / 12_000_000 / 2) clk12 = ~clk12;
  always #(1e9 / 25_175_000 / 2) clk25 = ~clk25;
  always #(1e9 / 48_000_000 / 2) clk48 = ~clk48;

  logic rst = 1;
  logic rx  = 1;   // serial line, idle high

  // ---------------------------------------------------------------------------
  // DUTs
  // ---------------------------------------------------------------------------
  logic [7:0] data12, data25, data48;
  logic       valid12, valid25, valid48;
  logic       ferr12, ferr25, ferr48;

  uart_rx #(.CLK_HZ(12_000_000), .BAUD(BAUD)) dut12 (
    .clk(clk12), .rst(rst), .rx(rx),
    .rx_data(data12), .rx_valid(valid12), .framing_err(ferr12));

  uart_rx #(.CLK_HZ(25_175_000), .BAUD(BAUD)) dut25 (
    .clk(clk25), .rst(rst), .rx(rx),
    .rx_data(data25), .rx_valid(valid25), .framing_err(ferr25));

  uart_rx #(.CLK_HZ(48_000_000), .BAUD(BAUD)) dut48 (
    .clk(clk48), .rst(rst), .rx(rx),
    .rx_data(data48), .rx_valid(valid48), .framing_err(ferr48));

  // ---------------------------------------------------------------------------
  // Monitors: count pulses and remember the last byte from each DUT
  // ---------------------------------------------------------------------------
  int         nvalid[3], nferr[3];
  logic [7:0] last[3];

  initial begin
    for (int i = 0; i < 3; i++) begin nvalid[i] = 0; nferr[i] = 0; last[i] = 0; end
  end

  always @(posedge clk12) begin
    if (valid12) begin nvalid[0]++; last[0] = data12; end
    if (ferr12)  nferr[0]++;
  end
  always @(posedge clk25) begin
    if (valid25) begin nvalid[1]++; last[1] = data25; end
    if (ferr25)  nferr[1]++;
  end
  always @(posedge clk48) begin
    if (valid48) begin nvalid[2]++; last[2] = data48; end
    if (ferr48)  nferr[2]++;
  end

  // ---------------------------------------------------------------------------
  // Check bookkeeping
  // ---------------------------------------------------------------------------
  int  pass_count = 0, fail_count = 0;
  string dut_name[3] = '{"12MHz", "25MHz", "48MHz"};

  task automatic check(input bit ok, input string what);
    if (ok) pass_count++;
    else begin
      fail_count++;
      $display("FAIL  t=%0t  %s", $time, what);
    end
  endtask

  // ---------------------------------------------------------------------------
  // send_byte: drive one 8N1 frame onto rx.
  //   err_pct  : sender baud error in percent (+2.0 means 2% fast)
  //   stop_val : value driven during the stop bit (0 makes a framing error)
  // ---------------------------------------------------------------------------
  task automatic send_byte(input logic [7:0] b, input real err_pct, input logic stop_val);
    real bit_ns;
    bit_ns = 1e9 / (BAUD * (1.0 + err_pct / 100.0));
    rx = 1'b0;                 #(bit_ns);   // start bit
    for (int i = 0; i < 8; i++) begin
      rx = b[i];               #(bit_ns);   // data, LSB first
    end
    rx = stop_val;             #(bit_ns);   // stop bit
    rx = 1'b1;                              // back to idle (no extra gap)
  endtask

  // Send a byte and check that every DUT received exactly it, with no error.
  task automatic send_and_check(input logic [7:0] b, input real err_pct);
    int v0[3], f0[3];
    for (int i = 0; i < 3; i++) begin v0[i] = nvalid[i]; f0[i] = nferr[i]; end
    send_byte(b, err_pct, 1'b1);
    for (int i = 0; i < 3; i++) begin
      check(nvalid[i] == v0[i] + 1 && last[i] == b && nferr[i] == f0[i],
            $sformatf("%s byte 0x%02h at %0.1f%% baud error: got %0d bytes, last=0x%02h, ferr=%0d",
                      dut_name[i], b, err_pct, nvalid[i] - v0[i], last[i], nferr[i] - f0[i]));
    end
  endtask

  // Fixed patterns, then N random bytes, all back to back at one baud error.
  task automatic burst(input real err_pct, input int n_random);
    logic [7:0] patterns[6] = '{8'h55, 8'hAA, 8'h00, 8'hFF, 8'h01, 8'h80};
    int f0;
    f0 = fail_count;
    foreach (patterns[i]) send_and_check(patterns[i], err_pct);
    for (int i = 0; i < n_random; i++) send_and_check($urandom_range(0, 255), err_pct);
    $display("%s  burst of %0d bytes at %+0.1f%% baud error",
             (fail_count == f0) ? "PASS" : "FAIL", 6 + n_random, err_pct);
  endtask

  // ---------------------------------------------------------------------------
  // Test sequence
  // ---------------------------------------------------------------------------
  initial begin
    int v0[3], f0[3], fc;

    $dumpvars(0, uart_rx_tb);

    #1000 rst = 0;
    #20000;                       // idle a while after reset

    // 1 & 2. Data at exact and off-nominal baud rates
    burst( 0.0, 200);
    burst( 2.0,  50);
    burst(-2.0,  50);
    burst( 3.0,  50);
    burst(-3.0,  50);

    // 3. Framing error: stop bit driven low
    fc = fail_count;
    for (int i = 0; i < 3; i++) begin v0[i] = nvalid[i]; f0[i] = nferr[i]; end
    send_byte(8'h3C, 0.0, 1'b0);
    #(3 * 1e9 / BAUD);            // line idle for a few bits
    for (int i = 0; i < 3; i++)
      check(nferr[i] == f0[i] + 1 && nvalid[i] == v0[i],
            $sformatf("%s bad stop bit: ferr=%0d valid=%0d (want 1, 0)",
                      dut_name[i], nferr[i] - f0[i], nvalid[i] - v0[i]));
    send_and_check(8'hC3, 0.0);   // receiver recovered?
    $display("%s  bad stop bit gives framing_err, then recovers",
             (fail_count == fc) ? "PASS" : "FAIL");

    // 4. Glitch: low for 1/4 bit on an idle line must be ignored
    fc = fail_count;
    #(5 * 1e9 / BAUD);
    for (int i = 0; i < 3; i++) begin v0[i] = nvalid[i]; f0[i] = nferr[i]; end
    rx = 0; #(0.25 * 1e9 / BAUD); rx = 1;
    #(12 * 1e9 / BAUD);
    for (int i = 0; i < 3; i++)
      check(nvalid[i] == v0[i] && nferr[i] == f0[i],
            $sformatf("%s glitch: valid=%0d ferr=%0d (want 0, 0)",
                      dut_name[i], nvalid[i] - v0[i], nferr[i] - f0[i]));
    send_and_check(8'h5A, 0.0);
    $display("%s  short glitch on idle line is ignored",
             (fail_count == fc) ? "PASS" : "FAIL");

    $display("------------------------------------------------------------");
    if (fail_count == 0) $display("ALL TESTS PASSED (%0d checks)", pass_count);
    else                 $display("%0d CHECKS FAILED, %0d passed", fail_count, pass_count);
    $finish;
  end

endmodule
