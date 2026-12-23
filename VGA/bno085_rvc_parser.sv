/*
//---------------------------------------------
// File:    
// Author:  
// Description: 
//---------------------------------------------
*/

// =============================================================================
// bno085_rvc_parser.sv : decode BNO085 UART-RVC packets from a byte stream
// -----------------------------------------------------------------------------
// In UART-RVC mode the BNO085 sends one 19-byte packet every 10 ms (100 Hz)
// at 115200 baud. Sending 19 bytes takes about 1.65 ms, so the line is idle
// for about 8 ms between packets.
//
//   Byte  Field        Notes
//   ----  -----------  -------------------------------------------------
//   0     0xAA         header
//   1     0xAA         header
//   2     index        packet counter, +1 per packet, wraps 255 -> 0
//   3-4   yaw          int16, little-endian (low byte first), 0.01 deg/LSB
//   5-6   pitch        int16, 0.01 deg/LSB
//   7-8   roll         int16, 0.01 deg/LSB
//   9-10  accel X      int16, milli-g (mg) per LSB
//   11-12 accel Y      int16, mg
//   13-14 accel Z      int16, mg
//   15    MI           motion intent (ignored)
//   16    MR           motion request (ignored)
//   17    reserved     ignored
//   18    checksum     (sum of bytes 2..17) mod 256
//
// FSM
//   HUNT_AA1 --0xAA--> HUNT_AA2 --0xAA--> COLLECT (17 bytes: index..checksum)
//   HUNT_AA2 --other--> HUNT_AA1
//   COLLECT, last byte: checksum good -> update outputs, pulse pkt_valid
//                       checksum bad  -> pulse chk_err
//                       either way    -> back to HUNT_AA1
//
// Staying in sync
//   0xAA can also show up inside the data, so the header alone can fool us.
//   Two things pull the parser back into step:
//   * The checksum. A packet framed wrongly almost always fails it, and we
//     go back to hunting for a header.
//   * The idle gap. If no byte arrives for GAP_US microseconds while we are
//     partway through a header or packet, we drop what we have and hunt
//     again. Bytes inside a packet arrive every ~87 us, while packets are
//     ~8 ms apart, so a gap always means "a new packet starts next". This
//     also cleans up after a lost byte (byte_err from the UART).
//
// The angle and acceleration outputs come straight from the byte buffer the
// packet is collected into (no second copy: that saved ~48 logic cells on a
// nearly full iCE40). So they are valid WITH pkt_valid and stay put for the
// ~8 ms until the next packet's bytes start arriving; during a packet, or
// after a bad checksum, they can hold a mix of old and new bytes. Read them
// only on pkt_valid (shake_detector does, within 3 clocks).
// =============================================================================
module bno085_rvc_parser #(
  parameter int CLK_HZ = 12_000_000,  // frequency of clk, in Hz
  parameter int GAP_US = 500          // idle time that resets the FSM, in us
) (
  input  logic              clk,
  input  logic              rst,       // active-high synchronous reset

  // Byte stream from uart_rx
  input  logic [7:0]        rx_data,
  input  logic              rx_valid,  // 1-clk pulse per received byte
  input  logic              byte_err,  // 1-clk pulse: a byte was lost (framing error)

  // Decoded fields of the last good packet (read them on pkt_valid; see header)
  output logic [7:0]        index,
  output logic signed [15:0] yaw,      // 0.01 deg
  output logic signed [15:0] pitch,    // 0.01 deg
  output logic signed [15:0] roll,     // 0.01 deg
  output logic signed [15:0] accel_x,  // mg
  output logic signed [15:0] accel_y,  // mg
  output logic signed [15:0] accel_z,  // mg

  output logic              pkt_valid, // 1-clk pulse: good packet, fields above valid now
  output logic              chk_err,   // 1-clk pulse: packet dropped, bad checksum
  output logic              dropped    // 1-clk pulse with pkt_valid: index skipped ahead,
                                       // so at least one packet was lost before this one
);

  // ---------------------------------------------------------------------------
  // Constants
  // ---------------------------------------------------------------------------
  localparam logic [7:0] HEADER    = 8'hAA;
  localparam int         N_BODY    = 17;            // bytes after the header
  localparam int         N_STORE   = 13;            // body bytes we keep: index..accel_z
  localparam int         LAST_POS  = N_BODY - 1;    // position of the checksum byte
  localparam int         GAP_CLKS  = (CLK_HZ / 1_000_000) * GAP_US;
  localparam int         GAP_W     = $clog2(GAP_CLKS + 1);

  // Byte positions sized to match the 5-bit `pos` register
  localparam logic [4:0] POS_LAST  = 5'(LAST_POS);
  localparam logic [4:0] POS_STORE = 5'(N_STORE);

  // ---------------------------------------------------------------------------
  // State
  // ---------------------------------------------------------------------------
  typedef enum logic [1:0] {
    HUNT_AA1,  // waiting for the first 0xAA
    HUNT_AA2,  // got one 0xAA, need a second
    COLLECT    // inside the packet body (index .. checksum)
  } state_t;

  state_t     state;
  logic [4:0] pos;                 // body byte position: 0 = index ... 16 = checksum
  logic [7:0] sum;                 // running checksum of body bytes 0..15
  logic [7:0] body [0:N_STORE-1];  // stored body bytes 0..12
  logic [GAP_W-1:0] idle_cnt;      // clocks since the last byte
  logic       have_prev;           // we have seen at least one good packet

  // Fields straight from the stored bytes (little-endian: low byte first).
  // body[0] is the index; each 16-bit field is {high byte, low byte}.
  assign yaw     = {body[2],  body[1]};
  assign pitch   = {body[4],  body[3]};
  assign roll    = {body[6],  body[5]};
  assign accel_x = {body[8],  body[7]};
  assign accel_y = {body[10], body[9]};
  assign accel_z = {body[12], body[11]};

  // ---------------------------------------------------------------------------
  // Idle-gap timer: counts clocks since the last byte, saturates at GAP_CLKS.
  // ---------------------------------------------------------------------------
  logic gap_timeout;
  assign gap_timeout = (idle_cnt == GAP_W'(GAP_CLKS));

  always_ff @(posedge clk) begin
    if (rst || rx_valid)   idle_cnt <= '0;
    else if (!gap_timeout) idle_cnt <= idle_cnt + 1'b1;
  end

  // ---------------------------------------------------------------------------
  // Main FSM
  // ---------------------------------------------------------------------------
  always_ff @(posedge clk) begin
    // Output pulses default low.
    pkt_valid <= 1'b0;
    chk_err   <= 1'b0;
    dropped   <= 1'b0;

    if (rst) begin
      state     <= HUNT_AA1;
      pos       <= '0;
      sum       <= '0;
      have_prev <= 1'b0;
      index     <= '0;
    end else if (byte_err || (gap_timeout && state != HUNT_AA1)) begin
      // Lost a byte, or the line went quiet mid-packet: start over.
      state <= HUNT_AA1;
    end else if (rx_valid) begin
      case (state)
        HUNT_AA1: begin
          if (rx_data == HEADER) state <= HUNT_AA2;
        end

        HUNT_AA2: begin
          if (rx_data == HEADER) begin
            state <= COLLECT;
            pos   <= '0;
            sum   <= '0;
          end else begin
            state <= HUNT_AA1;
          end
        end

        COLLECT: begin
          if (pos < POS_STORE) body[pos[3:0]] <= rx_data;

          if (pos == POS_LAST) begin
            // rx_data is the checksum byte; sum covers body bytes 0..15.
            state <= HUNT_AA1;
            if (rx_data == sum) begin
              pkt_valid <= 1'b1;
              dropped   <= have_prev && (body[0] != index + 8'd1);
              have_prev <= 1'b1;
              index     <= body[0];   // kept for `dropped` on the next packet
            end else begin
              chk_err <= 1'b1;
            end
          end else begin
            sum <= sum + rx_data;
            pos <= pos + 1'b1;
          end
        end

        default: state <= HUNT_AA1;
      endcase
    end
  end

endmodule
