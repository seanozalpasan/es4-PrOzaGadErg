// =============================================================================
// shake_detector.sv : turn BNO085 acceleration samples into erase requests
// -----------------------------------------------------------------------------
// Runs once per good IMU packet (pkt_valid, 100 Hz).
//
// What the rest of the design sees
//   erase_step     1-clk pulse: do ONE erase pass (shift the canvas down one
//                  pixel and decrement R, G, B of every pixel by 1).
//                  Light shaking sends these slowly, hard shaking quickly, so
//                  the image fades gradually or fast, but never all at once.
//   shake_level    0 = still, 1 = light shake, 2 = hard shake
//   shake_active   shake_level != 0
//   shake_strength 0..255, how hard it is being shaken right now (smoothed)
//
// The heuristic, step by step
//   1. jerk = |dAx| + |dAy| + |dAz|, the change in acceleration since the
//      previous sample (mg per 10 ms). Using the change removes gravity, so
//      holding the module still in any orientation gives ~0. L1 norm (sum of
//      absolute values) avoids multipliers.
//   2. Clip jerk at JERK_CLIP. A sharp knock (setting the breadboard down)
//      makes a few huge samples. Clipping stops one knock from looking like
//      seconds of shaking.
//   3. avg = leaky average of the clipped jerk:
//          acc <= acc - acc/2^AVG_SHIFT + jerk ,   avg = acc / 2^AVG_SHIFT
//      With AVG_SHIFT = 4 this is an average over roughly the last 16
//      samples (0.16 s). Shifts only, no multiplier or divider.
//   4. Levels with hysteresis AND debounce:
//        go up a level   after avg >= *_ON  for ON_PKTS  packets in a row
//        go down a level after avg <  *_OFF for OFF_PKTS packets in a row
//      Hysteresis (ON > OFF) stops flicker at a threshold. The debounce
//      (0.2 s) is what rejects a single knock or a quick flip: their avg
//      spike dies out before ON_PKTS packets go by, but real shaking keeps
//      it up.
//   5. While shaking, erase_step fires every LIGHT_STEP_PKTS packets
//      (level 1) or every HARD_STEP_PKTS packets (level 2).
//      The canvas has 2 bits per color channel, so 3 steps take any pixel
//      fully dark: about 3 s of light shaking or about 1 s of hard shaking.
//      Slow on purpose, so erasing feels like part of the fun.
//
// Rough physics behind the defaults (mean jerk per 10 ms sample):
//   holding still / sensor noise  : < 40 mg
//   slow tilt or flip             : 50-150 mg, for well under 0.2 s
//   light shake, 4 Hz +/-3 cm     : ~300 mg
//   hard shake,  5 Hz +/-8 cm     : ~1600 mg (clipped to 1000)
// These are estimates. Tune the *_ON / *_OFF values on real hardware.
// =============================================================================
module shake_detector #(
  parameter int JERK_CLIP       = 1000, // mg; per-sample jerk is clipped to this
  parameter int AVG_SHIFT       = 4,    // leaky average over ~2^AVG_SHIFT samples
  parameter int LIGHT_ON        = 150,  // mg; avg needed to enter light shake
  parameter int LIGHT_OFF       = 100,  // mg; avg below this leaves light shake
  parameter int HARD_ON         = 700,  // mg; avg needed to enter hard shake
  parameter int HARD_OFF        = 500,  // mg; avg below this drops to light
  parameter int ON_PKTS         = 20,   // packets above ON to go up a level (0.2 s)
  parameter int OFF_PKTS        = 30,   // packets below OFF to go down a level (0.3 s)
  parameter int LIGHT_STEP_PKTS = 100,  // packets between erase steps, light (1 per s)
  parameter int HARD_STEP_PKTS  = 35,   // packets between erase steps, hard (~3 per s)
  parameter int STRENGTH_SHIFT  = 2     // shake_strength = avg >> this, saturated to 255
) (
  input  logic               clk,
  input  logic               rst,        // active-high synchronous reset

  input  logic               pkt_valid,  // 1-clk pulse: new sample below
  input  logic signed [15:0] accel_x,    // mg
  input  logic signed [15:0] accel_y,    // mg
  input  logic signed [15:0] accel_z,    // mg

  output logic               erase_step,     // 1-clk pulse: do one erase pass
  output logic [1:0]         shake_level,    // 0 still, 1 light, 2 hard
  output logic               shake_active,   // shake_level != 0
  output logic [7:0]         shake_strength  // 0..255
);

  // ---------------------------------------------------------------------------
  // Widths
  // ---------------------------------------------------------------------------
  localparam int CLIP_W = $clog2(JERK_CLIP + 1);       // holds 0..JERK_CLIP
  localparam int ACC_W  = CLIP_W + AVG_SHIFT + 1;      // acc settles below (CLIP+1)*2^AVG_SHIFT
  localparam int CNT_W  = 8;                           // debounce / step counters

  localparam logic [1:0] STILL = 2'd0, LIGHT = 2'd1, HARD = 2'd2;

  // ---------------------------------------------------------------------------
  // Stage 1a (on pkt_valid): absolute change on each axis
  // Stage 1b (one clk later): jerk = sum of the three, clipped
  // ---------------------------------------------------------------------------
  // Split over two clocks so the subtract / negate / add / compare chain is
  // short enough for a 25 MHz clock. Costs nothing: samples come every 10 ms.
  //
  // Differences of two int16 values need 17 bits. Their absolute value fits
  // in 17 bits unsigned, and the sum of three in 19 bits.
  logic signed [15:0] prev_x, prev_y, prev_z;
  logic               have_prev;             // false until the first sample

  logic signed [16:0] dx, dy, dz;
  always_comb begin
    // 17'(signed value) sign-extends to 17 bits before subtracting
    dx = 17'(accel_x) - 17'(prev_x);
    dy = 17'(accel_y) - 17'(prev_y);
    dz = 17'(accel_z) - 17'(prev_z);
  end

  logic [16:0] abs_dx, abs_dy, abs_dz;       // registered
  logic        abs_valid;                    // 1-clk pulse, 1 clk after pkt_valid

  always_ff @(posedge clk) begin
    abs_valid <= 1'b0;
    if (rst) begin
      have_prev <= 1'b0;
      prev_x    <= '0;
      prev_y    <= '0;
      prev_z    <= '0;
      abs_dx    <= '0;
      abs_dy    <= '0;
      abs_dz    <= '0;
    end else if (pkt_valid) begin
      prev_x    <= accel_x;
      prev_y    <= accel_y;
      prev_z    <= accel_z;
      have_prev <= 1'b1;
      abs_valid <= 1'b1;
      if (!have_prev) begin                  // nothing to compare yet
        abs_dx <= '0;
        abs_dy <= '0;
        abs_dz <= '0;
      end else begin
        abs_dx <= (dx < 0) ? 17'(-dx) : 17'(dx);
        abs_dy <= (dy < 0) ? 17'(-dy) : 17'(dy);
        abs_dz <= (dz < 0) ? 17'(-dz) : 17'(dz);
      end
    end
  end

  logic [18:0] jerk_raw;
  assign jerk_raw = 19'(abs_dx) + 19'(abs_dy) + 19'(abs_dz);

  logic [CLIP_W-1:0] jerk;        // clipped jerk, registered
  logic              jerk_valid;  // 1-clk pulse, 2 clks after pkt_valid

  always_ff @(posedge clk) begin
    jerk_valid <= 1'b0;
    if (rst) begin
      jerk <= '0;
    end else if (abs_valid) begin
      jerk_valid <= 1'b1;
      if (jerk_raw > 19'(JERK_CLIP)) jerk <= CLIP_W'(JERK_CLIP);
      else                           jerk <= CLIP_W'(jerk_raw);
    end
  end

  // ---------------------------------------------------------------------------
  // Stage 2 (on jerk_valid): leaky average, level FSM, erase-step pacing
  // ---------------------------------------------------------------------------
  logic [ACC_W-1:0]  acc;
  logic [CLIP_W:0]   avg;     // acc >> AVG_SHIFT (average jerk in mg)
  assign avg = (CLIP_W + 1)'(acc >> AVG_SHIFT);

  logic [ACC_W-1:0]  acc_next;
  assign acc_next = acc - (acc >> AVG_SHIFT) + ACC_W'(jerk);

  // Should we move up / down a level, judging by this sample alone?
  logic want_up, want_down;
  always_comb begin
    want_up   = 1'b0;
    want_down = 1'b0;
    case (shake_level)
      STILL: want_up   = (avg >= (CLIP_W + 1)'(LIGHT_ON));
      LIGHT: begin
             want_up   = (avg >= (CLIP_W + 1)'(HARD_ON));
             want_down = (avg <  (CLIP_W + 1)'(LIGHT_OFF));
      end
      HARD:  want_down = (avg <  (CLIP_W + 1)'(HARD_OFF));
      default: ;
    endcase
  end

  logic [CNT_W-1:0] up_cnt, down_cnt, step_cnt;
  logic [CNT_W-1:0] step_period;
  assign step_period = (shake_level == HARD) ? CNT_W'(HARD_STEP_PKTS)
                                             : CNT_W'(LIGHT_STEP_PKTS);

  always_ff @(posedge clk) begin
    erase_step <= 1'b0;

    if (rst) begin
      acc         <= '0;
      shake_level <= STILL;
      up_cnt      <= '0;
      down_cnt    <= '0;
      step_cnt    <= '0;
    end else if (jerk_valid) begin
      acc <= acc_next;

      // Debounce: count consecutive samples that ask to go up (or down).
      up_cnt   <= want_up   ? up_cnt   + 1'b1 : '0;
      down_cnt <= want_down ? down_cnt + 1'b1 : '0;

      if (want_up && up_cnt == CNT_W'(ON_PKTS - 1)) begin
        shake_level <= shake_level + 1'b1;
        up_cnt      <= '0;
      end else if (want_down && down_cnt == CNT_W'(OFF_PKTS - 1)) begin
        shake_level <= shake_level - 1'b1;
        down_cnt    <= '0;
      end

      // Pace erase steps while shaking. The first step comes one period
      // after the shake starts.
      if (shake_level == STILL) begin
        step_cnt <= '0;
      end else if (step_cnt >= step_period - 1'b1) begin
        step_cnt   <= '0;
        erase_step <= 1'b1;
      end else begin
        step_cnt <= step_cnt + 1'b1;
      end
    end
  end

  // ---------------------------------------------------------------------------
  // Simple outputs
  // ---------------------------------------------------------------------------
  assign shake_active = (shake_level != STILL);

  logic [CLIP_W:0] strength_full;
  assign strength_full  = avg >> STRENGTH_SHIFT;
  assign shake_strength = (strength_full > 255) ? 8'd255 : strength_full[7:0];

endmodule
