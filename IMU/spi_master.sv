// spi_master.sv
// this sets the mode of the sensor to 
// mode 3 which is SPI. This also defines
// the three states of the sampling process
// (IDLE, LOWPH, and HIGHPH) and what values
// change

module spi_master #(
  parameter int HALF = 6            // clk cycles per SCK half-period: 12 MHz/(2*6) = 1 MHz
)(
  input  logic       clk, rst,      
  input  logic       start,         // 1-cycle pulse
  input  logic [7:0] tx,            // transmit
  output logic [7:0] rx,            // receive
  output logic       done,          // 1-cycle pulse when byte complete
  output logic       sck, mosi,     
  input  logic       miso
);
  typedef enum logic [1:0] {IDLE, LOWPH, HIGHPH} state_t;
  state_t state;

  logic [7:0] sh;
  logic [2:0] bitcnt;
  logic [$clog2(HALF)-1:0] cnt;     // $clog2 returns the ceiling of base 2 log
  logic miso_s1, miso_s2;

  always_ff @(posedge clk) {miso_s2, miso_s1} <= {miso_s1, miso};

  always_ff @(posedge clk) begin
    done <= 1'b0;
    if (rst) begin
      state <= IDLE; sck <= 1'b1; mosi <= 1'b0; cnt <= '0; bitcnt <= '0;
    end else begin
      case (state)
        IDLE: begin
          sck <= 1'b1;
          if (start) begin
            sh     <= {tx[6:0], 1'b0};
            mosi   <= tx[7];         // first bit, changes with the falling edge
            sck    <= 1'b0;
            cnt    <= '0;
            bitcnt <= '0;
            state  <= LOWPH;
          end
        end
        LOWPH: begin                 // SCK low, wait half period, then rising edge
          if (cnt == HALF-1) begin
            cnt   <= '0;
            sck   <= 1'b1;
            rx    <= {rx[6:0], miso_s2};   // sample on rising edge
            state <= HIGHPH;
          end else cnt <= cnt + 1'b1;
        end
        HIGHPH: begin                // SCK high, wait half period, then falling edge
          if (cnt == HALF-1) begin
            cnt <= '0;
            if (bitcnt == 3'd7) begin
              done  <= 1'b1;
              state <= IDLE;
            end else begin
              bitcnt <= bitcnt + 1'b1;
              sck    <= 1'b0;
              mosi   <= sh[7];
              sh     <= {sh[6:0], 1'b0};
              state  <= LOWPH;
            end
          end else cnt <= cnt + 1'b1;
        end
      endcase
    end
  end
endmodule