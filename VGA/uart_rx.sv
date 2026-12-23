/*
//---------------------------------------------
// File:    
// Author:  
// Description: 
//---------------------------------------------
*/

// =============================================================================
// uart_rx.sv : 8N1 UART receiver with 16x oversampling
// -----------------------------------------------------------------------------
// Part of the Shake-To-Erase IMU path (BNO085 in UART-RVC mode -> FPGA).
//
// Line format (8N1): idle high, 1 start bit (low), 8 data bits LSB first,
// 1 stop bit (high). No parity.
//
// How it works
//   1. The raw pin is asynchronous to clk, so it goes through a 2-flop
//      synchronizer before anything else looks at it.
//   2. A fractional "baud tick" generator produces OVERSAMPLE (16) ticks per
//      bit period. A plain integer divider is NOT good enough: at 12 MHz,
//      12e6 / (16 * 115200) = 6.51, and rounding to 6 or 7 would put us
//      ~8% off baud, far outside UART tolerance. Instead we add
//      BAUD*OVERSAMPLE to an accumulator every clock and emit a tick each
//      time it passes CLK_HZ. The average tick rate is exact; individual
//      ticks jitter by one clk, which is tiny compared to a bit period.
//   3. In IDLE, a low sample on a tick is a possible start bit. That tick
//      becomes phase 0 of the start bit.
//   4. Each bit is OVERSAMPLE ticks long. We take samples at phases 7, 8, 9
//      (around the bit center) and use a 2-of-3 majority vote, which rejects
//      a single noisy sample.
//   5. If the start bit's vote is high, it was a glitch: back to IDLE.
//   6. After the stop bit's vote (phase 9, just past its center) we finish
//      immediately instead of waiting out the rest of the stop bit. That
//      leaves slack to catch the next start edge when the sender's clock is
//      a little faster than ours.
//   7. Stop bit high  -> rx_valid pulses for one clk with rx_data.
//      Stop bit low   -> framing_err pulses for one clk, the byte is dropped,
//                        and we wait for the line to return high before
//                        hunting for a new start bit.
//
// Clock tolerance: simulated OK with the sender's baud off by +/-3%
// (see uart_rx_tb.sv). The iCE40 internal oscillator can drift a few
// percent, so if framing_err fires a lot on hardware, suspect the clock.
// =============================================================================
module uart_rx #(
  parameter int CLK_HZ     = 12_000_000,  // frequency of clk, in Hz
  parameter int BAUD       = 115_200,     // bits per second
  parameter int OVERSAMPLE = 16           // ticks per bit (must be >= 10)
) (
  input  logic       clk,
  input  logic       rst,          // active-high synchronous reset
  input  logic       rx,           // raw, asynchronous serial input pin
  output logic [7:0] rx_data,      // received byte, valid when rx_valid = 1
  output logic       rx_valid,     // 1-clk pulse: new good byte in rx_data
  output logic       framing_err   // 1-clk pulse: stop bit was low, byte dropped
);

  // ---------------------------------------------------------------------------
  // Derived constants
  // ---------------------------------------------------------------------------
  localparam int TICK_INC = BAUD * OVERSAMPLE;          // added to acc every clk
  localparam int ACC_W    = $clog2(CLK_HZ + TICK_INC) + 1;
  localparam int PH_W     = $clog2(OVERSAMPLE);         // width of phase counter

  // Phases (within a bit) at which we take the three majority-vote samples.
  localparam int SAMPLE_A = OVERSAMPLE / 2 - 1;         // 7 for 16x
  localparam int SAMPLE_B = OVERSAMPLE / 2;             // 8
  localparam int SAMPLE_C = OVERSAMPLE / 2 + 1;         // 9 (last sample)

  // The same constants sized to the registers they are compared with
  // (keeps width-checking lint tools quiet).
  localparam logic [ACC_W-1:0] INC_C   = ACC_W'(TICK_INC);
  localparam logic [ACC_W-1:0] CLK_C   = ACC_W'(CLK_HZ);
  localparam logic [PH_W-1:0]  PH_A    = PH_W'(SAMPLE_A);
  localparam logic [PH_W-1:0]  PH_B    = PH_W'(SAMPLE_B);
  localparam logic [PH_W-1:0]  PH_C    = PH_W'(SAMPLE_C);
  localparam logic [PH_W-1:0]  PH_LAST = PH_W'(OVERSAMPLE - 1);

  // The tick generator needs at least one clk per tick.
  initial begin
    if (CLK_HZ <= TICK_INC)
      $error("uart_rx: CLK_HZ (%0d) must be greater than BAUD*OVERSAMPLE (%0d)",
             CLK_HZ, TICK_INC);
  end

  // ---------------------------------------------------------------------------
  // 1. Two-flop synchronizer. Reset to 1 because an idle UART line is high.
  // ---------------------------------------------------------------------------
  logic rx_meta, rx_sync;

  always_ff @(posedge clk) begin
    if (rst) begin
      rx_meta <= 1'b1;
      rx_sync <= 1'b1;
    end else begin
      rx_meta <= rx;
      rx_sync <= rx_meta;
    end
  end

  // ---------------------------------------------------------------------------
  // 2. Fractional baud-tick generator (OVERSAMPLE ticks per bit on average).
  // ---------------------------------------------------------------------------
  logic [ACC_W-1:0] acc;
  logic             tick;

  always_ff @(posedge clk) begin
    if (rst) begin
      acc  <= '0;
      tick <= 1'b0;
    end else if (acc + INC_C >= CLK_C) begin
      acc  <= acc + INC_C - CLK_C;
      tick <= 1'b1;
    end else begin
      acc  <= acc + INC_C;
      tick <= 1'b0;
    end
  end

  // ---------------------------------------------------------------------------
  // 3-7. Receive FSM
  // ---------------------------------------------------------------------------
  typedef enum logic [2:0] {
    IDLE,       // line high, waiting for a low sample (possible start bit)
    START,      // inside the start bit, confirming it is really low
    DATA,       // receiving 8 data bits, LSB first
    STOP,       // checking the stop bit
    WAIT_HIGH   // after a framing error: wait for the line to go idle again
  } state_t;

  state_t          state;
  logic [PH_W-1:0] phase;     // tick count within the current bit
  logic [2:0]      bit_idx;   // which data bit we are on (0..7)
  logic [2:0]      votes;     // the three samples taken near the bit center
  logic [7:0]      shift;     // data bits collect here

  // 2-of-3 majority of the two samples already stored plus the current
  // synchronized sample (used on the SAMPLE_C tick, when the third arrives).
  logic bit_value;
  assign bit_value = (votes[1] & votes[0]) | (votes[1] & rx_sync) | (votes[0] & rx_sync);

  always_ff @(posedge clk) begin
    // Default: output pulses last one clk.
    rx_valid    <= 1'b0;
    framing_err <= 1'b0;

    if (rst) begin
      state   <= IDLE;
      phase   <= '0;
      bit_idx <= '0;
      votes   <= '0;
      shift   <= '0;
      rx_data <= '0;
    end else if (tick) begin
      // Everything below advances once per oversample tick.
      phase <= phase + 1'b1;

      // Store the first two vote samples; the third is used directly.
      if (phase == PH_A || phase == PH_B)
        votes <= {votes[1:0], rx_sync};

      case (state)
        IDLE: begin
          phase <= '0;
          if (!rx_sync) begin
            state <= START;
            phase <= PH_W'(1);    // this tick counts as phase 0
          end
        end

        START: begin
          if (phase == PH_C) begin
            if (bit_value) state <= IDLE;   // was a glitch, not a start bit
          end else if (phase == PH_LAST) begin
            state   <= DATA;
            bit_idx <= '0;
          end
        end

        DATA: begin
          if (phase == PH_C) begin
            shift <= {bit_value, shift[7:1]};   // LSB arrives first
          end else if (phase == PH_LAST) begin
            if (bit_idx == 3'd7) state <= STOP;
            bit_idx <= bit_idx + 1'b1;
          end
        end

        STOP: begin
          if (phase == PH_C) begin
            if (bit_value) begin
              rx_data  <= shift;
              rx_valid <= 1'b1;
              state    <= IDLE;
            end else begin
              framing_err <= 1'b1;
              state       <= WAIT_HIGH;
            end
          end
        end

        WAIT_HIGH: begin
          phase <= '0;
          if (rx_sync) state <= IDLE;
        end

        default: state <= IDLE;
      endcase
    end
  end

endmodule
