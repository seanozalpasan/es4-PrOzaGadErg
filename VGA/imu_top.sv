/*
//---------------------------------------------
// File:    imu_top.sv
// Author:  Steven, Sean, and Claude
// Description: The main driver file for the IMU, laying out and connecting
//              every imu module
//---------------------------------------------
*/

// =============================================================================
// imu_top.sv : BNO085 IMU -> shake-to-erase. THE module the team integrates.
// -----------------------------------------------------------------------------
//   imu_rx pin -> uart_rx -> bno085_rvc_parser -> shake_detector -> erase_step
//
// Wiring (BNO085 breakout in UART-RVC mode)
//   VIN -> 3V3 (NOT 5V), GND -> GND, P0 -> 3V3, SDA -> imu_rx pin,
//   RST -> imu_rst_n pin (optional). Everything else unconnected.
//
// All the shake thresholds live in shake_detector.sv.
// =============================================================================
module imu_top #(
  parameter int CLK_HZ = 12_000_000
) (
  input  logic               clk,
  input  logic               rst,              // active-high synchronous reset
  input  logic               imu_rx,           // from BNO085 SDA pin

  output logic               erase_step,       // 1 clk: do one erase pass
  output logic [1:0]         shake_level,      // 0 still, 1 light, 2 hard
  output logic               shake_active,     // shake_level != 0
  output logic [7:0]         shake_strength,   // 0..255
  output logic               imu_alive,        // packets arriving

  output logic signed [15:0] accel_x, accel_y, accel_z,  // mg
  output logic signed [15:0] yaw, pitch, roll,           // 0.01 deg

  output logic               link_err          // 1-clk pulse: UART framing error
                                               // or bad checksum (debug)
);

  // ---------------------------------------------------------------------------
  // Serial receiver
  // ---------------------------------------------------------------------------
  logic [7:0] rx_data;
  logic       rx_valid, framing_err;

  uart_rx #(.CLK_HZ(CLK_HZ), .BAUD(115_200)) u_uart (
    .clk(clk), .rst(rst), .rx(imu_rx),
    .rx_data(rx_data), .rx_valid(rx_valid), .framing_err(framing_err));

  // ---------------------------------------------------------------------------
  // Packet parser
  // ---------------------------------------------------------------------------
  logic [7:0] index;
  logic       pkt_valid, chk_err, dropped;

  bno085_rvc_parser #(.CLK_HZ(CLK_HZ)) u_parser (
    .clk(clk), .rst(rst),
    .rx_data(rx_data), .rx_valid(rx_valid), .byte_err(framing_err),
    .index(index), .yaw(yaw), .pitch(pitch), .roll(roll),
    .accel_x(accel_x), .accel_y(accel_y), .accel_z(accel_z),
    .pkt_valid(pkt_valid), .chk_err(chk_err), .dropped(dropped));

  assign link_err = framing_err | chk_err;

  // ---------------------------------------------------------------------------
  // imu_alive: a good packet within the last ALIVE_CLKS (100 ms = 10 packets)
  // ---------------------------------------------------------------------------
  // Two short counters instead of one long one (a single 22-bit counter at
  // 25 MHz was too slow to meet timing):
  //   ms_cnt    : makes a 1 ms tick
  //   alive_cnt : milliseconds left before we call the IMU dead; reloaded by
  //               every good packet, counts down on each tick.
  // Both are down-counters that wrap to all ones past zero, so their top bit
  // means "reached the end". Testing one bit is faster than comparing a
  // whole count against a constant.
  localparam int MS_CLKS  = CLK_HZ / 1000;
  localparam int MS_W     = $clog2(MS_CLKS) + 1;          // +1 for the wrap bit
  localparam int ALIVE_MS = 100;
  localparam int ALIVE_W  = $clog2(ALIVE_MS) + 1;

  logic [MS_W-1:0]    ms_cnt;
  logic               ms_tick;
  logic [ALIVE_W-1:0] alive_cnt;
  logic               timed_out;

  assign ms_tick   = ms_cnt[MS_W-1];
  assign timed_out = alive_cnt[ALIVE_W-1];

  always_ff @(posedge clk) begin
    if (rst || ms_tick) ms_cnt <= MS_W'(MS_CLKS - 2);     // -2: the wrap clk counts too
    else                ms_cnt <= ms_cnt - 1'b1;
  end

  always_ff @(posedge clk) begin
    if (rst)                         alive_cnt <= '1;      // start timed out
    else if (pkt_valid)              alive_cnt <= ALIVE_W'(ALIVE_MS - 1);
    else if (ms_tick && !timed_out)  alive_cnt <= alive_cnt - 1'b1;
  end

  assign imu_alive = !timed_out;

  // ---------------------------------------------------------------------------
  // Shake detector (held in reset while no packets arrive)
  // ---------------------------------------------------------------------------
  // The reset is registered: it reaches every flip-flop in the detector, and
  // a registered signal leaves a whole clock period for that wide fan-out.
  logic shake_rst;
  always_ff @(posedge clk) shake_rst <= rst || timed_out;

  shake_detector u_shake (
    .clk(clk), .rst(shake_rst),
    .pkt_valid(pkt_valid), .accel_x(accel_x), .accel_y(accel_y), .accel_z(accel_z),
    .erase_step(erase_step), .shake_level(shake_level),
    .shake_active(shake_active), .shake_strength(shake_strength));

endmodule
