// bno08x_ctrl.sv
// this file resets the sensor,
// configures it, reads the SPI data
// packets and extracts the X/Y/Z coords
//
// Rewrite notes:
//  - no byte array and no function ROM: the bytes we need are captured
//    straight into named registers as they arrive over SPI
//  - the X/Y/Z outputs are assigned in a separate ST_PARSE state, one clock
//    after the last byte arrives, so the final byte (Z high) is never stale
//  - a timeout in ST_WAKE sends the FSM back to reset instead of hanging
//  - widths match, and every case has a default

module bno08x_ctrl #(
  parameter int CLK_HZ = 12_000_000
)(
  input  logic clk, rst,
  // pins
  output logic spi_sck, spi_mosi, spi_cs_n,
  input  logic spi_miso,
  input  logic bno_int_n,
  output logic bno_rst_n, bno_wake_n,
  // output: linear acceleration, Q8 (256 = 1 m/s^2)
  output logic signed [15:0] ax, ay, az,
  output logic               acc_valid,     // 1-cycle pulse per new sample
  // bring-up status
  output logic               dbg_hdr_ok,    // sticky: a plausible SHTP packet header has been read
  output logic               dbg_cfg        // sticky: Set Feature command has been sent
);
  // ---------- SPI byte engine ----------
  logic       sp_start, sp_done;
  logic [7:0] sp_tx, sp_rx;
  spi_master #(.HALF(CLK_HZ/2_000_000)) u_spi (
    .clk, .rst, .start(sp_start), .tx(sp_tx), .rx(sp_rx), .done(sp_done),
    .sck(spi_sck), .mosi(spi_mosi), .miso(spi_miso));

  // ---------- INT synchronizer ----------
  logic int_s1, int_s2;
  always_ff @(posedge clk) {int_s2, int_s1} <= {int_s1, bno_int_n};

  // ---------- Controller state ----------
  typedef enum logic [3:0] {
    ST_RST, ST_IDLE, ST_WAKE,
    ST_WR_SETUP, ST_WR_BYTE, ST_WR_WAIT,
    ST_RD_SETUP, ST_RD_BYTE, ST_RD_WAIT,
    ST_PARSE, ST_GAP
  } state_t;
  state_t state;

  logic [23:0] timer;
  logic [15:0] idx;                  // byte index within the current packet
  logic [14:0] pkt_len;              // SHTP length (continuation bit removed)
  logic [7:0]  chan;
  logic        configured, seen_pkt;
  assign dbg_cfg = configured;

  localparam logic [23:0] T_RST     = 24'(CLK_HZ/1000*5);    // 5 ms reset pulse
  localparam logic [23:0] T_QUIET   = 24'(CLK_HZ/1000*20);   // 20 ms of silence before configuring
  localparam logic [23:0] T_SETUP   = 16;               // CS setup time (clk cycles)
  localparam logic [23:0] T_WAKE_TO = 24'(CLK_HZ/10);        // 100 ms: give up waiting for INT
  localparam logic [23:0] T_GAP     = 256;              // pause so INT can deassert

  // ---------- Set Feature command: enable Linear Acceleration @ 50 Hz ----------
  // 4-byte SHTP header + 17-byte payload = 21 bytes (idx 0..20).
  // Written as plain comparisons so it is ordinary logic, not a ROM.
  logic [7:0] wr_byte;
  assign wr_byte =
      (idx[4:0] == 5'd0)  ? 8'h15 :   // length LSB (21)
      (idx[4:0] == 5'd2)  ? 8'h02 :   // channel 2 = control
      (idx[4:0] == 5'd4)  ? 8'hFD :   // Set Feature Command
      (idx[4:0] == 5'd5)  ? 8'h04 :   // feature report ID: linear acceleration
      (idx[4:0] == 5'd9)  ? 8'h20 :   // report interval = 20000 us = 0x00004E20 (LE)
      (idx[4:0] == 5'd10) ? 8'h4E :
                            8'h00;    // everything else (length MSB, seq, flags...) is 0

  // ---------- Capture of the first sensor report in a packet ----------
  // Payload starts at packet byte 4. The report may be preceded by a 5-byte
  // timebase report (first payload byte 0xFB), so the report starts at
  // payload byte 0 or 5. "rel" is the byte position inside the report:
  //   rel 0 = report ID, 4/5 = X lo/hi, 6/7 = Y lo/hi, 8/9 = Z lo/hi
  logic [7:0] rid, xl, xh, yl, yh, zl, zh;
  logic       got_all;               // set once Z high has been captured
  logic [4:0] off;                   // 0 or 5, learned from the first payload byte

  logic [4:0] off_now;               // like off, but valid on the cycle byte 4 arrives
  assign off_now = (idx == 16'd4) ? ((sp_rx == 8'hFB) ? 5'd5 : 5'd0) : off;

  logic [7:0] rel;
  assign rel = idx[7:0] - 8'd4 - {3'b000, off_now};

  logic in_window;                   // only look at the first few bytes of a packet
  assign in_window = (idx >= 16'd4) && (idx < 16'd32);

  logic last_byte;                   // the byte arriving now is the last one in the packet
  assign last_byte = (idx >= 16'd3) && ((idx + 1'b1) >= {1'b0, pkt_len});

  // ---------- Controller FSM ----------
  always_ff @(posedge clk) begin
    sp_start  <= 1'b0;
    acc_valid <= 1'b0;

    if (rst) begin
      state <= ST_RST; timer <= '0;
      bno_rst_n <= 1'b0; bno_wake_n <= 1'b1; spi_cs_n <= 1'b1;
      configured <= 1'b0; seen_pkt <= 1'b0; dbg_hdr_ok <= 1'b0;
    end else begin
      case (state)
        // Hold RST low; PS0 (wake_n) is high when RST releases -> SPI mode selected
        ST_RST: begin
          bno_rst_n <= 1'b0; bno_wake_n <= 1'b1; spi_cs_n <= 1'b1;
          timer <= timer + 1'b1;
          if (timer == T_RST) begin
            bno_rst_n <= 1'b1; timer <= '0; state <= ST_IDLE;
          end
        end

        ST_IDLE: begin
          if (!int_s2) begin
            // new packet: clear what we captured from the last one
            idx <= '0; timer <= '0; state <= ST_RD_SETUP;
            rid <= 8'h00; got_all <= 1'b0; off <= 5'd0;
          end else if (!configured && seen_pkt) begin
            timer <= timer + 1'b1;
            if (timer == T_QUIET) begin timer <= '0; state <= ST_WAKE; end
          end
        end

        // ---- write path: wake the BNO, wait for INT, send command ----
        ST_WAKE: begin
          bno_wake_n <= 1'b0;
          timer <= timer + 1'b1;
          if (!int_s2) begin
            idx <= '0; timer <= '0; state <= ST_WR_SETUP;
          end else if (timer == T_WAKE_TO) begin
            // BNO never answered: release WAKE and start over from reset
            bno_wake_n <= 1'b1; timer <= '0;
            configured <= 1'b0; seen_pkt <= 1'b0;
            state <= ST_RST;
          end
        end
        ST_WR_SETUP: begin
          spi_cs_n <= 1'b0;
          timer <= timer + 1'b1;
          if (timer == T_SETUP) state <= ST_WR_BYTE;
        end
        ST_WR_BYTE: begin
          sp_tx <= wr_byte;
          sp_start <= 1'b1;
          state <= ST_WR_WAIT;
        end
        ST_WR_WAIT: if (sp_done) begin
          if (idx == 16'd20) begin
            spi_cs_n <= 1'b1; bno_wake_n <= 1'b1;
            configured <= 1'b1; timer <= '0; state <= ST_GAP;
          end else begin
            idx <= idx + 1'b1; state <= ST_WR_BYTE;
          end
        end

        // ---- read path: header then payload in a single CS assertion ----
        ST_RD_SETUP: begin
          spi_cs_n <= 1'b0;
          timer <= timer + 1'b1;
          if (timer == T_SETUP) state <= ST_RD_BYTE;
        end
        ST_RD_BYTE: begin
          sp_tx <= 8'h00; sp_start <= 1'b1; state <= ST_RD_WAIT;
        end
        ST_RD_WAIT: if (sp_done) begin
          // header fields
          case (idx)
            16'd0:   pkt_len[7:0]  <= sp_rx;
            16'd1:   pkt_len[14:8] <= sp_rx[6:0];   // bit 7 = continuation flag
            16'd2:   chan          <= sp_rx;
            default: ;
          endcase

          // payload bytes we care about
          if (idx == 16'd4) off <= off_now;
          if (in_window) begin
            case (rel)
              8'd0:    rid <= sp_rx;
              8'd4:    xl  <= sp_rx;
              8'd5:    xh  <= sp_rx;
              8'd6:    yl  <= sp_rx;
              8'd7:    yh  <= sp_rx;
              8'd8:    zl  <= sp_rx;
              8'd9:    begin zh <= sp_rx; got_all <= 1'b1; end
              default: ;
            endcase
          end

          if (last_byte) begin
            spi_cs_n <= 1'b1;
            seen_pkt <= 1'b1;
            if (pkt_len >= 15'd4 && pkt_len <= 15'd1024 && chan <= 8'd5) dbg_hdr_ok <= 1'b1;
            timer <= '0;
            state <= ST_PARSE;          // parse next cycle, once every byte is in its register
          end else begin
            idx <= idx + 1'b1; state <= ST_RD_BYTE;
          end
        end

        // channel 3 = sensor reports; report ID 0x04 = linear acceleration
        ST_PARSE: begin
          if (chan == 8'h03 && rid == 8'h04 && got_all) begin
            ax <= {xh, xl};
            ay <= {yh, yl};
            az <= {zh, zl};
            acc_valid <= 1'b1;
          end
          state <= ST_GAP;
        end

        // short pause so INT can deassert before we look at it again
        ST_GAP: begin
          timer <= timer + 1'b1;
          if (timer == T_GAP) begin timer <= '0; state <= ST_IDLE; end
        end

        default: begin
          timer <= '0; configured <= 1'b0; seen_pkt <= 1'b0;
          state <= ST_RST;
        end
      endcase
    end
  end
endmodule