// top.sv
// this file has the instantiation
// of bno08x_ctrl and shake_detect.
// Need to add the VGA pins later. The
// FPGA's red onboard LED will turn on
// when it reaches the shake threshold

// top.sv  --  BRING-UP VERSION: the three LEDs show how far the IMU link has got
//   BLUE  : off      = no valid packet from the IMU yet (wiring / mode / power problem)
//           blinking = IMU talked to us, but Set Feature not sent yet
//           solid on = IMU configured (Set Feature sent)
//   GREEN : blinks about once a second while acceleration samples are arriving (50 Hz stream)
//   RED   : toggles on each shake (threshold lowered to 1500 for bring-up)
// LEDs are active-low (0 = on).
module top (
  input  logic clk12,
  output logic spi_sck, spi_mosi, spi_cs_n,
  input  logic spi_miso,
  input  logic bno_int_n,
  output logic bno_rst_n, bno_wake_n,
  output logic led_r, led_g, led_b
);
  // power-on reset
  logic [3:0] por = '0;
  logic rst;
  always_ff @(posedge clk12) if (!por[3]) por <= por + 1'b1;
  assign rst = !por[3];

  logic signed [15:0] ax, ay, az;
  logic acc_valid, shake, hdr_ok, cfg;

  bno08x_ctrl u_bno (.clk(clk12), .rst, .spi_sck, .spi_mosi, .spi_cs_n, .spi_miso,
                     .bno_int_n, .bno_rst_n, .bno_wake_n,
                     .ax, .ay, .az, .acc_valid, .dbg_hdr_ok(hdr_ok), .dbg_cfg(cfg));

  shake_detect #(.THRESH(1500)) u_shake (.clk(clk12), .rst, .valid(acc_valid),
                                         .ax, .ay, .az, .shake);

  // red: toggle on shake
  logic shake_state;
  always_ff @(posedge clk12) begin
    if (rst) shake_state <= 1'b1;
    else if (shake) shake_state <= ~shake_state;
  end
  assign led_r = shake_state;

  // green: heartbeat, toggles every 25 samples (~0.5 s at 50 Hz)
  logic [4:0] hb_cnt;
  logic       hb;
  always_ff @(posedge clk12) begin
    if (rst) begin hb_cnt <= '0; hb <= 1'b1; end
    else if (acc_valid) begin
      if (hb_cnt == 5'd24) begin hb_cnt <= '0; hb <= ~hb; end
      else hb_cnt <= hb_cnt + 1'b1;
    end
  end
  assign led_g = hb;

  // blue: link status (blink = heard from IMU, solid = configured)
  logic [22:0] blink_cnt;
  always_ff @(posedge clk12) blink_cnt <= blink_cnt + 1'b1;
  logic blue_on;
  assign blue_on = cfg ? 1'b1 : (hdr_ok ? blink_cnt[22] : 1'b0);
  assign led_b = ~blue_on;
endmodule