// =============================================================================
// imu_top_tb.sv : end-to-end testbench for imu_top
// -----------------------------------------------------------------------------
// Sends real serialized UART-RVC packets (115200 baud) into imu_top and checks
// what the rest of the team will see: imu_alive, shake_level, erase_step,
// link_err. The sensor sends a packet every 10 ms; here packets are sent
// about 2 ms apart to keep the simulation short (the shake detector counts
// packets, not time).
//
//   1. Before any packet          -> imu_alive = 0
//   2. 50 still packets           -> imu_alive = 1, level 0, no erase steps
//   3. 250 light-shake packets    -> level 1, about 2 erase steps
//   4. 150 hard-shake packets     -> level 2, about 3 erase steps
//   5. One corrupted packet       -> one link_err pulse
//   6. No packets for 150 ms      -> imu_alive = 0, level back to 0
//
// Run:
//   iverilog -g2012 -o t.vvp uart_rx.sv bno085_rvc_parser.sv shake_detector.sv \
//            imu_top.sv imu_top_tb.sv && vvp t.vvp
// =============================================================================
`timescale 1ns / 1ps

module imu_top_tb;

  localparam int  CLK_HZ = 12_000_000;
  localparam real BIT_NS = 1e9 / 115_200;
  localparam real PI     = 3.14159265358979;

  logic clk = 0;
  always #(1e9 / CLK_HZ / 2) clk = ~clk;
  logic rst = 1;
  logic rx  = 1;

  logic               erase_step, shake_active, imu_alive, link_err;
  logic [1:0]         shake_level;
  logic [7:0]         shake_strength;
  logic signed [15:0] accel_x, accel_y, accel_z, yaw, pitch, roll;

  imu_top #(.CLK_HZ(CLK_HZ)) dut (
    .clk(clk), .rst(rst), .imu_rx(rx),
    .erase_step(erase_step), .shake_level(shake_level),
    .shake_active(shake_active), .shake_strength(shake_strength),
    .imu_alive(imu_alive),
    .accel_x(accel_x), .accel_y(accel_y), .accel_z(accel_z),
    .yaw(yaw), .pitch(pitch), .roll(roll),
    .link_err(link_err));

  // ---------------------------------------------------------------------------
  // Monitor
  // ---------------------------------------------------------------------------
  int n_steps = 0, n_err = 0, max_level = 0;
  always @(posedge clk) begin
    if (erase_step) n_steps++;
    if (link_err)   n_err++;
    if (shake_level > max_level) max_level = shake_level;
  end
  task automatic reset_stats(); n_steps = 0; n_err = 0; max_level = 0; endtask

  int pass_count = 0, fail_count = 0;
  task automatic check(input bit ok, input string what);
    if (ok) begin pass_count++; $display("PASS  %s", what); end
    else    begin fail_count++; $display("FAIL  %s", what); end
  endtask

  // ---------------------------------------------------------------------------
  // Serial drivers
  // ---------------------------------------------------------------------------
  task automatic send_byte(input logic [7:0] b);
    rx = 1'b0; #(BIT_NS);
    for (int i = 0; i < 8; i++) begin rx = b[i]; #(BIT_NS); end
    rx = 1'b1; #(BIT_NS);
  endtask

  logic [7:0] pkt_index = 0;

  // One RVC packet with these accelerations (yaw/pitch/roll = 0)
  task automatic send_packet(input int x, input int y, input int z, input bit corrupt = 0);
    logic [7:0] pkt [19];
    logic [7:0] sum;
    logic [15:0] ux, uy, uz;
    ux = 16'(x); uy = 16'(y); uz = 16'(z);
    pkt = '{8'hAA, 8'hAA, pkt_index, 0, 0, 0, 0, 0, 0,
            ux[7:0], ux[15:8], uy[7:0], uy[15:8], uz[7:0], uz[15:8], 0, 0, 0, 0};
    sum = 0;
    for (int k = 2; k <= 17; k++) sum = sum + pkt[k];
    pkt[18] = corrupt ? ~sum : sum;
    for (int k = 0; k < 19; k++) send_byte(pkt[k]);
    pkt_index++;
    #(100_000);                       // 0.1 ms idle between packets
  endtask

  task automatic still(input int n);
    for (int i = 0; i < n; i++) send_packet(0, 0, 1000);
  endtask

  task automatic shake(input int n, input real hz, input real amp);
    for (int i = 0; i < n; i++)
      send_packet($rtoi(amp * $sin(2 * PI * hz * i / 100.0)), 0, 1000);
  endtask

  // ---------------------------------------------------------------------------
  // Test sequence
  // ---------------------------------------------------------------------------
  initial begin
    $dumpvars(0, imu_top_tb);
    #1000 rst = 0;
    #100_000;

    // 1. Nothing sent yet
    check(imu_alive == 0, "imu_alive is 0 before any packet");

    // 2. Still
    reset_stats();
    still(50);
    check(imu_alive == 1 && max_level == 0 && n_steps == 0 && n_err == 0,
          $sformatf("50 still packets: alive=%0d level=%0d steps=%0d errs=%0d",
                    imu_alive, max_level, n_steps, n_err));
    check(accel_z == 1000, $sformatf("accel_z passes through: %0d", accel_z));

    // 3. Light shake
    reset_stats();
    shake(250, 4.0, 1900);
    check(max_level == 1 && n_steps >= 1 && n_steps <= 3,
          $sformatf("250 light-shake packets: level=%0d steps=%0d (want 1, 1-3)", max_level, n_steps));

    // 4. Hard shake
    reset_stats();
    shake(150, 5.0, 6000);
    check(max_level == 2 && n_steps >= 2,
          $sformatf("150 hard-shake packets: level=%0d steps=%0d (want 2, >= 2)", max_level, n_steps));

    // 5. A corrupted packet
    reset_stats();
    send_packet(0, 0, 1000, 1);
    check(n_err == 1, $sformatf("corrupted packet: link_err pulses=%0d (want 1)", n_err));

    // 6. Sensor goes silent
    #(150_000_000);                   // 150 ms
    check(imu_alive == 0 && shake_level == 0,
          $sformatf("150 ms silence: alive=%0d level=%0d (want 0, 0)", imu_alive, shake_level));

    $display("------------------------------------------------------------");
    if (fail_count == 0) $display("ALL TESTS PASSED (%0d checks)", pass_count);
    else                 $display("%0d CHECKS FAILED, %0d passed", fail_count, pass_count);
    $finish;
  end

endmodule
