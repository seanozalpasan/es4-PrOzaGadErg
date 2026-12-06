// =============================================================================
// bno085_rvc_parser_tb.sv : self-checking testbench for bno085_rvc_parser
// -----------------------------------------------------------------------------
// Tests the real chain: serial line -> uart_rx -> bno085_rvc_parser.
// Packets are serialized bit by bit at 115200 baud, like the BNO085 sends them.
//
// Tests
//   1. Valid packet with known values (yaw 90.00 deg, az = +1000 mg, ...)
//   2. Next packet in sequence: accepted, no `dropped`
//   3. Corrupted checksum: chk_err, outputs unchanged
//   4. Garbage bytes containing 0xAA right before a packet: resyncs
//   5. Garbage ending in 0xAA, idle gap, packet: gap timeout resyncs
//   6. Truncated packet, idle gap, packet: resyncs
//   7. Payload containing 0xAA 0xAA: still decodes correctly
//   8. Index jumps ahead: `dropped` pulses
//   9. Index wraps 255 -> 0: no `dropped`
//
// Run at 12 MHz (default) or another clock with -P:
//   iverilog -g2012 -o p.vvp uart_rx.sv bno085_rvc_parser.sv bno085_rvc_parser_tb.sv && vvp p.vvp
//   iverilog -g2012 -P bno085_rvc_parser_tb.CLK_HZ=25175000 -o p.vvp ... && vvp p.vvp
// =============================================================================
`timescale 1ns / 1ps

module bno085_rvc_parser_tb #(parameter int CLK_HZ = 12_000_000);

  localparam int  BAUD   = 115_200;
  localparam real BIT_NS = 1e9 / BAUD;

  // ---------------------------------------------------------------------------
  // Clock, reset, serial line
  // ---------------------------------------------------------------------------
  logic clk = 0;
  always #(1e9 / CLK_HZ / 2) clk = ~clk;

  logic rst = 1;
  logic rx  = 1;

  // ---------------------------------------------------------------------------
  // DUT chain
  // ---------------------------------------------------------------------------
  logic [7:0] rx_data;
  logic       rx_valid, framing_err;

  uart_rx #(.CLK_HZ(CLK_HZ), .BAUD(BAUD)) u_uart (
    .clk(clk), .rst(rst), .rx(rx),
    .rx_data(rx_data), .rx_valid(rx_valid), .framing_err(framing_err));

  logic [7:0]         index;
  logic signed [15:0] yaw, pitch, roll, accel_x, accel_y, accel_z;
  logic               pkt_valid, chk_err, dropped;

  bno085_rvc_parser #(.CLK_HZ(CLK_HZ)) dut (
    .clk(clk), .rst(rst),
    .rx_data(rx_data), .rx_valid(rx_valid), .byte_err(framing_err),
    .index(index), .yaw(yaw), .pitch(pitch), .roll(roll),
    .accel_x(accel_x), .accel_y(accel_y), .accel_z(accel_z),
    .pkt_valid(pkt_valid), .chk_err(chk_err), .dropped(dropped));

  // ---------------------------------------------------------------------------
  // Monitor: count output pulses
  // ---------------------------------------------------------------------------
  int n_pkt = 0, n_chk = 0, n_drop = 0, n_ferr = 0;
  always @(posedge clk) begin
    if (pkt_valid)   n_pkt++;
    if (chk_err)     n_chk++;
    if (dropped)     n_drop++;
    if (framing_err) n_ferr++;
  end

  // ---------------------------------------------------------------------------
  // Check bookkeeping
  // ---------------------------------------------------------------------------
  int pass_count = 0, fail_count = 0;

  task automatic check(input bit ok, input string what);
    if (ok) pass_count++;
    else begin
      fail_count++;
      $display("FAIL  t=%0t  %s", $time, what);
    end
  endtask

  // Check the pulse counters changed by exactly the expected amounts.
  int p0, c0, d0;
  task automatic mark();
    p0 = n_pkt; c0 = n_chk; d0 = n_drop;
  endtask
  task automatic expect_counts(input int dp, input int dc, input int dd, input string what);
    check(n_pkt - p0 == dp && n_chk - c0 == dc && n_drop - d0 == dd,
          $sformatf("%s: pkt_valid=%0d chk_err=%0d dropped=%0d (want %0d %0d %0d)",
                    what, n_pkt - p0, n_chk - c0, n_drop - d0, dp, dc, dd));
  endtask

  // Check the output registers hold these values.
  task automatic expect_fields(input logic [7:0] i,
                               input logic signed [15:0] y, p, r, ax, ay, az,
                               input string what);
    check(index == i && yaw == y && pitch == p && roll == r &&
          accel_x == ax && accel_y == ay && accel_z == az,
          $sformatf("%s: got idx=%0d ypr=%0d,%0d,%0d acc=%0d,%0d,%0d", what,
                    index, yaw, pitch, roll, accel_x, accel_y, accel_z));
  endtask

  // ---------------------------------------------------------------------------
  // Serial drivers
  // ---------------------------------------------------------------------------
  task automatic send_byte(input logic [7:0] b);
    rx = 1'b0; #(BIT_NS);
    for (int i = 0; i < 8; i++) begin rx = b[i]; #(BIT_NS); end
    rx = 1'b1; #(BIT_NS);
  endtask

  task automatic idle(input real us);
    rx = 1'b1; #(us * 1000.0);
  endtask

  // Build and send one RVC packet. n_bytes < 19 truncates it;
  // corrupt = 1 sends a wrong checksum. Ends with a 1 ms idle gap
  // (the real sensor leaves ~8 ms; 1 ms keeps the simulation short).
  task automatic send_packet(input logic [7:0] i,
                             input logic signed [15:0] y, p, r, ax, ay, az,
                             input bit corrupt = 0, input int n_bytes = 19);
    logic [7:0] pkt [19];
    logic [7:0] sum;
    pkt[0]  = 8'hAA;   pkt[1]  = 8'hAA;   pkt[2]  = i;
    pkt[3]  = y[7:0];  pkt[4]  = y[15:8];
    pkt[5]  = p[7:0];  pkt[6]  = p[15:8];
    pkt[7]  = r[7:0];  pkt[8]  = r[15:8];
    pkt[9]  = ax[7:0]; pkt[10] = ax[15:8];
    pkt[11] = ay[7:0]; pkt[12] = ay[15:8];
    pkt[13] = az[7:0]; pkt[14] = az[15:8];
    pkt[15] = 8'h00;   pkt[16] = 8'h00;   pkt[17] = 8'h00;   // MI, MR, reserved
    sum = 0;
    for (int k = 2; k <= 17; k++) sum = sum + pkt[k];
    pkt[18] = corrupt ? ~sum : sum;
    for (int k = 0; k < n_bytes; k++) send_byte(pkt[k]);
    idle(1000);
  endtask

  // ---------------------------------------------------------------------------
  // Test sequence
  // ---------------------------------------------------------------------------
  initial begin
    int fc;

    $dumpvars(0, bno085_rvc_parser_tb);

    #1000 rst = 0;
    idle(200);

    // 1. Known values. yaw 9000 = 90.00 deg; accel in mg.
    mark();
    send_packet(8'd16, 16'sd9000, -16'sd4500, 16'sd17999, -16'sd1000, 16'sd1234, 16'sd1000);
    expect_counts(1, 0, 0, "1 valid packet");
    expect_fields(8'd16, 9000, -4500, 17999, -1000, 1234, 1000, "1 valid packet fields");

    // 2. Next index in sequence
    mark();
    send_packet(8'd17, -16'sd18000, 16'sd9000, -16'sd1, 16'sd0, -16'sd32768, 16'sd32767);
    expect_counts(1, 0, 0, "2 next packet");
    expect_fields(8'd17, -18000, 9000, -1, 0, -32768, 32767, "2 next packet fields");

    // 3. Bad checksum: rejected, outputs keep the packet-2 values
    mark();
    send_packet(8'd18, 16'sd111, 16'sd222, 16'sd333, 16'sd444, 16'sd555, 16'sd666, 1);
    expect_counts(0, 1, 0, "3 bad checksum");
    expect_fields(8'd17, -18000, 9000, -1, 0, -32768, 32767, "3 outputs unchanged");

    // 4. Garbage with 0xAA in it, then a packet with no gap in between.
    //    Index 19 follows good packet 17, so `dropped` is expected
    //    (packet 18 was lost to the bad checksum).
    mark();
    send_byte(8'h12); send_byte(8'hAA); send_byte(8'h34); send_byte(8'hAA); send_byte(8'h56);
    send_packet(8'd19, 16'sd1, 16'sd2, 16'sd3, 16'sd4, 16'sd5, 16'sd6);
    expect_counts(1, 0, 1, "4 garbage with 0xAA, back to back");
    expect_fields(8'd19, 1, 2, 3, 4, 5, 6, "4 fields");

    // 5. Garbage that ends in 0xAA, then an idle gap. Without the gap
    //    timeout, the parser would take that 0xAA as the first header byte.
    mark();
    send_byte(8'h77); send_byte(8'hAA);
    idle(1000);
    send_packet(8'd20, 16'sd10, 16'sd20, 16'sd30, 16'sd40, 16'sd50, 16'sd60);
    expect_counts(1, 0, 0, "5 garbage ending in 0xAA + gap");
    expect_fields(8'd20, 10, 20, 30, 40, 50, 60, "5 fields");

    // 6. Truncated packet (first 10 bytes only), gap, then a full packet.
    //    The truncated one is silently discarded by the gap timeout.
    mark();
    send_packet(8'd21, 16'sd7, 16'sd7, 16'sd7, 16'sd7, 16'sd7, 16'sd7, 0, 10);
    send_packet(8'd22, 16'sd8, 16'sd8, 16'sd8, 16'sd8, 16'sd8, 16'sd8);
    expect_counts(1, 0, 1, "6 truncated packet then good");
    expect_fields(8'd22, 8, 8, 8, 8, 8, 8, "6 fields");

    // 7. 0xAAAA inside the payload must not confuse anything
    mark();
    send_packet(8'd23, 16'shAAAA, 16'shAAAA, 16'sh00AA, 16'shAA00, 16'shAAAA, 16'shAAAA);
    expect_counts(1, 0, 0, "7 payload full of 0xAA");
    expect_fields(8'd23, 16'shAAAA, 16'shAAAA, 16'sh00AA, 16'shAA00, 16'shAAAA, 16'shAAAA,
                  "7 fields");

    // 8. Index jumps from 23 to 30
    mark();
    send_packet(8'd30, 16'sd0, 16'sd0, 16'sd0, 16'sd0, 16'sd0, 16'sd1000);
    expect_counts(1, 0, 1, "8 index gap");

    // 9. Wrap: 255 then 0 (255 itself is a jump from 30, so dropped once)
    mark();
    send_packet(8'd255, 16'sd0, 16'sd0, 16'sd0, 16'sd0, 16'sd0, 16'sd1000);
    send_packet(8'd0,   16'sd0, 16'sd0, 16'sd0, 16'sd0, 16'sd0, 16'sd1000);
    send_packet(8'd1,   16'sd0, 16'sd0, 16'sd0, 16'sd0, 16'sd0, 16'sd1000);
    expect_counts(3, 0, 1, "9 wrap 255 -> 0 -> 1");

    check(n_ferr == 0, $sformatf("no UART framing errors (got %0d)", n_ferr));

    $display("------------------------------------------------------------");
    $display("CLK_HZ = %0d", CLK_HZ);
    if (fail_count == 0) $display("ALL TESTS PASSED (%0d checks)", pass_count);
    else                 $display("%0d CHECKS FAILED, %0d passed", fail_count, pass_count);
    $finish;
  end

endmodule
