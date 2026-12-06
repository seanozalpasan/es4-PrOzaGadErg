// shake_detect.sv
// this file computes the value of 
// |x| + |y| + |z|. The THRESH parameter
// is also configurable to change the response
// of the IMU when it is moving at a certain
// threshold (in m/s^2)

module shake_detect #(
  parameter int THRESH  = 4000,        // Q8: 4000/256 = 15.6 m/s^2 -- tune this!
  parameter int HOLDOFF = 3_000_000    // ~250 ms at 12 MHz, avoids retriggering
)(
  input  logic clk, rst,
  input  logic valid,
  input  logic signed [15:0] ax, ay, az,
  output logic shake                    // 1-cycle pulse
);
  function automatic logic [15:0] absval(input logic signed [15:0] v);
    absval = v[15] ? (~v + 16'd1) : v;
  endfunction

  logic [17:0] mag;
  logic [21:0] hold;

  always_ff @(posedge clk) begin
    shake <= 1'b0;
    if (rst) hold <= '0;
    else begin
      if (hold != 0) hold <= hold - 1'b1;
      if (valid) begin
        mag = absval(ax) + absval(ay) + absval(az);
        if (mag > THRESH && hold == 0) begin
          shake <= 1'b1;
          hold  <= HOLDOFF;
        end
      end
    end
  end
endmodule