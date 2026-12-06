// =============================================================================
// shake_detector_tb.sv : self-checking testbench for shake_detector
// -----------------------------------------------------------------------------
// Drives pkt_valid and accel_x/y/z directly with synthetic motion, one
// "packet" per 100 Hz sample (the detector only counts packets, so the
// simulation sends them a few clocks apart to run fast).
//
// Scenarios (all values in mg, gravity included, plus +/-15 mg noise)
//   1. Lying still, 3 s                       -> never shakes, no erase steps
//   2. A sharp knock (breadboard set down)    -> never shakes
//   3. Two knocks 0.3 s apart (pick up, set down) -> never shakes
//   4. Quick 180-degree flip in 0.2 s         -> never shakes
//   5. Light shake: 4 Hz, +/-1.9 g, 4 s       -> level 1 only, 1 step/s
//   6. Stop                                   -> back to level 0, steps stop
//   7. Hard shake: 5 Hz, +/-6 g X, +/-3 g Y   -> reaches level 2, ~3 steps/s
//   8. Stop                                   -> back to level 0
//
// Run:
//   iverilog -g2012 -o s.vvp shake_detector.sv shake_detector_tb.sv && vvp s.vvp
// =============================================================================
`timescale 1ns / 1ps

module shake_detector_tb;

  localparam real PI = 3.14159265358979;
  localparam real FS = 100.0;           // samples per second

  logic clk = 0;
  always #5 clk = ~clk;
  logic rst = 1;

  logic               pkt_valid = 0;
  logic signed [15:0] ax = 0, ay = 0, az = 0;
  logic               erase_step, shake_active;
  logic [1:0]         shake_level;
  logic [7:0]         shake_strength;

  shake_detector dut (
    .clk(clk), .rst(rst),
    .pkt_valid(pkt_valid), .accel_x(ax), .accel_y(ay), .accel_z(az),
    .erase_step(erase_step), .shake_level(shake_level),
    .shake_active(shake_active), .shake_strength(shake_strength));

  // ---------------------------------------------------------------------------
  // Monitor: count erase steps, track the highest level and strength seen
  // ---------------------------------------------------------------------------
  int n_steps = 0;
  int max_level = 0, max_strength = 0;
  always @(posedge clk) begin
    if (erase_step) n_steps++;
    if (shake_level > max_level)       max_level    = shake_level;
    if (shake_strength > max_strength) max_strength = shake_strength;
  end

  task automatic reset_stats();
    n_steps = 0; max_level = 0; max_strength = 0;
  endtask

  // ---------------------------------------------------------------------------
  // Check bookkeeping
  // ---------------------------------------------------------------------------
  int pass_count = 0, fail_count = 0;

  task automatic check(input bit ok, input string what);
    if (ok) begin pass_count++; $display("PASS  %s", what); end
    else    begin fail_count++; $display("FAIL  %s", what); end
  endtask

  // ---------------------------------------------------------------------------
  // Sample drivers
  // ---------------------------------------------------------------------------
  function automatic logic signed [15:0] mg(input real v);
    int noisy;
    noisy = $rtoi(v) + $signed($urandom_range(0, 30)) - 15;
    if (noisy >  32767) noisy =  32767;
    if (noisy < -32768) noisy = -32768;
    return 16'(noisy);
  endfunction

  // Send one sample (one "packet"), then wait a few clocks.
  task automatic sample(input real x, input real y, input real z);
    @(negedge clk);
    ax = mg(x); ay = mg(y); az = mg(z);
    pkt_valid = 1;
    @(negedge clk);
    pkt_valid = 0;
    repeat (8) @(negedge clk);
  endtask

  task automatic still(input real seconds);
    for (int i = 0; i < $rtoi(seconds * FS); i++) sample(0, 0, 1000);
  endtask

  // Sharp knock on the Z axis: a spike, a rebound, then ringing
  task automatic knock();
    sample(0, 0, 4000);
    sample(0, 0, -1000);
    sample(0, 0, 2000);
    sample(0, 0, 1200);
  endtask

  // Rotate 180 degrees about Y in `seconds`: gravity moves from +Z through
  // +X to -Z.
  task automatic flip(input real seconds);
    int n = $rtoi(seconds * FS);
    for (int i = 1; i <= n; i++) begin
      real th = PI * i / n;
      sample(1000 * $sin(th), 0, 1000 * $cos(th));
    end
  endtask

  // Shake back and forth: sinusoidal acceleration on X and Y, gravity on Z
  task automatic shake(input real seconds, input real hz, input real amp_x, input real amp_y);
    for (int i = 0; i < $rtoi(seconds * FS); i++) begin
      real ph = 2 * PI * hz * i / FS;
      sample(amp_x * $sin(ph), amp_y * $sin(ph + 0.5), 1000);
    end
  endtask

  // ---------------------------------------------------------------------------
  // Test sequence
  // ---------------------------------------------------------------------------
  initial begin
    $dumpvars(0, shake_detector_tb);
    repeat (5) @(negedge clk);
    rst = 0;

    // 1. Lying still
    reset_stats();
    still(3.0);
    check(max_level == 0 && n_steps == 0,
          $sformatf("still 3 s: max level %0d, %0d steps, max strength %0d", max_level, n_steps, max_strength));

    // 2. One knock
    reset_stats();
    knock(); still(1.0);
    check(max_level == 0 && n_steps == 0,
          $sformatf("one knock: max level %0d, %0d steps, max strength %0d", max_level, n_steps, max_strength));

    // 3. Two knocks 0.3 s apart
    reset_stats();
    knock(); still(0.3); knock(); still(1.0);
    check(max_level == 0 && n_steps == 0,
          $sformatf("two knocks 0.3 s apart: max level %0d, %0d steps, max strength %0d", max_level, n_steps, max_strength));

    // 4. Quick flip over, then flip back
    reset_stats();
    flip(0.2); still(0.5);
    check(max_level == 0 && n_steps == 0,
          $sformatf("180-degree flip in 0.2 s: max level %0d, %0d steps, max strength %0d", max_level, n_steps, max_strength));
    still(1.0);

    // 5. Light shake for 4 s: about 0.2 s to detect, then a step every
    //    1 s, so steps at about 1.2, 2.2 and 3.2 s.
    reset_stats();
    shake(4.0, 4.0, 1900, 0);
    check(max_level == 1 && n_steps >= 2 && n_steps <= 4,
          $sformatf("light shake 4 s: max level %0d, %0d steps (want level 1, 2-4 steps), max strength %0d",
                    max_level, n_steps, max_strength));

    // 6. Stop: level drops to 0 within ~0.5 s, then no more steps
    still(0.6);
    check(shake_level == 0, $sformatf("light shake stops: level %0d after 0.6 s", shake_level));
    reset_stats();
    still(1.0);
    check(n_steps == 0, $sformatf("no steps once still: %0d", n_steps));

    // 7. Hard shake for 3 s: level 2 after ~0.4 s, then a step every
    //    0.35 s, so about 7 steps (vs about 3 for the same time light).
    reset_stats();
    shake(3.0, 5.0, 6000, 3000);
    check(max_level == 2 && n_steps >= 6 && n_steps <= 8,
          $sformatf("hard shake 3 s: max level %0d, %0d steps (want level 2, 6-8 steps), max strength %0d",
                    max_level, n_steps, max_strength));

    // 8. Stop: two debounced steps down (2 -> 1 -> 0)
    still(1.0);
    check(shake_level == 0, $sformatf("hard shake stops: level %0d after 1 s", shake_level));

    $display("------------------------------------------------------------");
    if (fail_count == 0) $display("ALL TESTS PASSED (%0d checks)", pass_count);
    else                 $display("%0d CHECKS FAILED, %0d passed", fail_count, pass_count);
    $finish;
  end

endmodule
