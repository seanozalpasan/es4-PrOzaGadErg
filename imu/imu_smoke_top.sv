// =============================================================================
// imu_smoke_top.sv : hardware test and tuning rig for imu_top on the Upduino
// -----------------------------------------------------------------------------
// NOT part of the team design. A standalone top level that runs imu_top and
// shows what it is doing on the Upduino's RGB LED, so the shake thresholds
// can be tuned by hand.
//
// What the LED means
//   GREEN   packets arriving, module held still
//   BLUE    light shake (shake_level 1)
//   RED     hard shake  (shake_level 2)
//   short blink off : one erase_step. 1 blink/s for a light shake,
//           about 3 blinks/s for a hard shake.
//   WHITE flash : UART framing error or bad checksum. Rare = fine.
//           Constant white = baud timing off; check the 12M -> pin 35 wire.
//   DARK    no packets. Check SDA -> pin 3, GND, and P0 -> 3V3.
//
// Clock: the board's 12 MHz oscillator, brought in on pin 35 by a jumper wire
// from the "12M" header pin (no soldering needed). Set USE_INTERNAL_OSC = 1
// to use the iCE40's internal oscillator (48 MHz / 4 = 12 MHz) instead. That
// needs no wire but is less accurate (datasheet: up to +/-10%).
//
// On power-up the FPGA holds the sensor in reset (imu_rst_n low) for ~10 ms,
// so it restarts and reads its P0/P1 mode pins with the FPGA ready to listen.
// =============================================================================
module imu_smoke_top #(
  parameter bit USE_INTERNAL_OSC = 0
) (
  input  logic clk_12m,     // pin 35, jumper from the 12M header pin
  input  logic imu_rx,      // pin 3,  from BNO085 SDA (sensor TX in UART modes)
  output logic imu_rst_n,   // pin 21, to BNO085 RST (active low)
  output logic led_red,     // pin 41
  output logic led_green,   // pin 39
  output logic led_blue     // pin 40
);

  localparam int CLK_HZ = 12_000_000;

  // ---------------------------------------------------------------------------
  // Clock source
  // ---------------------------------------------------------------------------
  logic clk;

  generate
    if (USE_INTERNAL_OSC) begin : g_hfosc
      SB_HFOSC #(.CLKHF_DIV("0b10")) u_hfosc (   // 0b10 = divide 48 MHz by 4
        .CLKHFPU(1'b1), .CLKHFEN(1'b1), .CLKHF(clk),
        .TRIM0(), .TRIM1(), .TRIM2(), .TRIM3(), .TRIM4(),   // trim inputs unused
        .TRIM5(), .TRIM6(), .TRIM7(), .TRIM8(), .TRIM9());
    end else begin : g_ext
      assign clk = clk_12m;
    end
  endgenerate

  // ---------------------------------------------------------------------------
  // Power-on reset. FPGA flip-flops start at 0 after configuration, so a
  // counter that starts at 0 gives us a reset that lasts until it saturates.
  //   rst        : first ~5 ms
  //   imu_rst_n  : low for the first ~10 ms, then released
  // ---------------------------------------------------------------------------
  localparam int RST_CLKS     = CLK_HZ / 200;   // 5 ms
  localparam int IMU_RST_CLKS = CLK_HZ / 100;   // 10 ms
  localparam int POR_W = $clog2(IMU_RST_CLKS + 1);
  localparam logic [POR_W-1:0] RST_C     = POR_W'(RST_CLKS);
  localparam logic [POR_W-1:0] IMU_RST_C = POR_W'(IMU_RST_CLKS);

  logic [POR_W-1:0] por_cnt = '0;
  logic rst;

  always_ff @(posedge clk) begin
    if (por_cnt != IMU_RST_C) por_cnt <= por_cnt + 1'b1;
  end

  assign rst       = (por_cnt < RST_C);
  assign imu_rst_n = (por_cnt == IMU_RST_C);

  // ---------------------------------------------------------------------------
  // The IMU block under test
  // ---------------------------------------------------------------------------
  logic               erase_step, shake_active, imu_alive, link_err;
  logic [1:0]         shake_level;
  logic [7:0]         shake_strength;
  logic signed [15:0] accel_x, accel_y, accel_z, yaw, pitch, roll;

  imu_top #(.CLK_HZ(CLK_HZ)) u_imu (
    .clk(clk), .rst(rst), .imu_rx(imu_rx),
    .erase_step(erase_step), .shake_level(shake_level),
    .shake_active(shake_active), .shake_strength(shake_strength),
    .imu_alive(imu_alive),
    .accel_x(accel_x), .accel_y(accel_y), .accel_z(accel_z),
    .yaw(yaw), .pitch(pitch), .roll(roll),
    .link_err(link_err));

  // ---------------------------------------------------------------------------
  // LED timers
  // ---------------------------------------------------------------------------
  localparam int BLINK_CLKS = CLK_HZ / 10;     // 100 ms off per erase_step
  localparam int ERR_CLKS   = CLK_HZ / 10;     // 100 ms white per link error
  localparam int BLINK_W    = $clog2(BLINK_CLKS + 1);
  localparam int ERR_W      = $clog2(ERR_CLKS + 1);

  logic [BLINK_W-1:0] blink_timer;
  logic [ERR_W-1:0]   err_timer;

  always_ff @(posedge clk) begin
    if (rst) begin
      blink_timer <= '0;
      err_timer   <= '0;
    end else begin
      if (erase_step)            blink_timer <= BLINK_W'(BLINK_CLKS);
      else if (blink_timer != 0) blink_timer <= blink_timer - 1'b1;

      if (link_err)              err_timer <= ERR_W'(ERR_CLKS);
      else if (err_timer != 0)   err_timer <= err_timer - 1'b1;
    end
  end

  // ---------------------------------------------------------------------------
  // Pick the color
  // ---------------------------------------------------------------------------
  logic red_on, green_on, blue_on;

  always_comb begin
    {red_on, green_on, blue_on} = 3'b000;               // dark: no packets
    if (err_timer != 0)          {red_on, green_on, blue_on} = 3'b111;  // white
    else if (!imu_alive)         {red_on, green_on, blue_on} = 3'b000;
    else if (blink_timer != 0)   {red_on, green_on, blue_on} = 3'b000;  // step blink
    else if (shake_level == 2'd2) red_on   = 1'b1;
    else if (shake_level == 2'd1) blue_on  = 1'b1;
    else                          green_on = 1'b1;
  end

  // The RGB LED pins are current-sink outputs that must go through the
  // iCE40's dedicated LED driver. Lowest current setting: plenty bright.
  SB_RGBA_DRV #(
    .CURRENT_MODE("0b1"),         // half-current mode
    .RGB0_CURRENT("0b000001"),
    .RGB1_CURRENT("0b000001"),
    .RGB2_CURRENT("0b000001")
  ) u_rgb (
    .CURREN(1'b1), .RGBLEDEN(1'b1),
    .RGB0PWM(green_on), .RGB1PWM(blue_on), .RGB2PWM(red_on),
    .RGB0(led_green),   .RGB1(led_blue),   .RGB2(led_red));

endmodule
