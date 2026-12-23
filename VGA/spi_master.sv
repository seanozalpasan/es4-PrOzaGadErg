/*
//---------------------------------------------
// File:    
// Author:  
// Description: 
//---------------------------------------------
*/

// SPI master, mode 0 (CPOL 0, CPHA 0), MSB first, one byte per `start`.
// Used to talk to the microSD card. SPI is full duplex: every byte sent
// clocks one byte back in, so "read a byte" means "send 0xFF and look at rxByte".
//
// Mode 0 timing (what the SD card expects):
//   - SCK idles low.
//   - MOSI must be valid before each SCK rising edge; the card samples it there.
//   - The card changes MISO just after each SCK falling edge.
//
// SCK speed is an INPUT (`halfPeriod`), not a parameter, because SD cards must
// be initialized at <= 400 kHz and can then be switched to a fast clock.
//   SCK frequency = CLK_HZ / (2 * halfPeriod)
//   at 25.175 MHz: halfPeriod 32 -> 393 kHz (init),  halfPeriod 2 -> 6.3 MHz.
//
// Why MISO is sampled at the END of the high half (just before SCK falls),
// not at the rising edge:
//   MISO comes from outside, unrelated to our clock edges, so it goes through
//   a 2-FF synchronizer, which makes the value we see 2 clocks old. The card
//   changed MISO right after the PREVIOUS falling edge, so sampling just
//   before the next falling edge gives the card the most time to settle.
//   With the 2-clock synchronizer delay, the value we sample left the pin
//   (2 * halfPeriod - 2) clocks after the falling edge. With halfPeriod >= 2
//   that is at least 2 clocks (about 80 ns), plenty for the card and the
//   adapter's buffer. So: halfPeriod must be >= 2. halfPeriod 1 (12.6 MHz)
//   would sample on the very edge where MISO changes.
//
// CS is NOT handled here: the SD controller drives CS itself, because the
// SD protocol keeps CS low across many bytes (a whole command or data block).

module spi_master #(
    parameter int DIV_WIDTH = 6             // width of halfPeriod (max 63)
) (
    input  logic                 clk,
    input  logic                 rst,         // active-high, synchronous
    input  logic [DIV_WIDTH-1:0] halfPeriod,  // clk cycles per SCK half, >= 2
    input  logic                 start,       // 1-clk pulse; ignored while busy
    input  logic [7:0]           txByte,      // byte to send, read on start
    output logic [7:0]           rxByte,      // byte received, valid when done
    output logic                 busy,        // high while a byte is in flight
    output logic                 done,        // 1-clk pulse when rxByte is ready
    output logic                 sck,
    output logic                 mosi,
    input  logic                 miso          // async pin, pulled up
);

    // 1. Bring MISO into the clk domain (it is driven by the card, from outside).
    // No reset needed: rst lasts far longer than the 2 clocks this takes to fill.
    logic [1:0] misoSync;
    always_ff @(posedge clk)
        misoSync <= {misoSync[0], miso};

    logic [DIV_WIDTH-1:0] halfCnt;   // counts clk cycles within one SCK half
    logic [2:0]           bitCnt;    // which bit (0 = MSB) is on the wire
    logic [6:0]           txRest;    // bits still to send after the one on MOSI
    logic [7:0]           rxShift;   // bits received so far

    // Last clock of the current SCK half period.
    logic halfDone;
    assign halfDone = (halfCnt == halfPeriod - DIV_WIDTH'(1));

    assign rxByte = rxShift;

    always_ff @(posedge clk) begin
        if (rst) begin
            busy    <= 1'b0;
            done    <= 1'b0;
            sck     <= 1'b0;   // mode 0 idle
            mosi    <= 1'b1;   // idle high: SD cards read all-1s as "nothing"
            halfCnt <= '0;
            bitCnt  <= '0;
            txRest  <= '0;
            rxShift <= '0;
        end else begin
            done <= 1'b0;      // default: pulse lasts one clock

            if (!busy) begin
                if (start) begin
                    // Put the MSB on MOSI now; SCK stays low for one half
                    // period, so MOSI is set up before the first rising edge.
                    busy    <= 1'b1;
                    txRest  <= txByte[6:0];
                    mosi    <= txByte[7];
                    bitCnt  <= '0;
                    halfCnt <= '0;
                end
            end else if (!halfDone) begin
                halfCnt <= halfCnt + DIV_WIDTH'(1);
            end else begin
                halfCnt <= '0;
                if (!sck) begin
                    // End of the low half: rising edge. The card samples MOSI.
                    sck <= 1'b1;
                end else begin
                    // End of the high half: sample MISO, then falling edge.
                    sck     <= 1'b0;
                    rxShift <= {rxShift[6:0], misoSync[1]};
                    if (bitCnt == 3'd7) begin
                        // All 8 bits done. rxShift gets its last bit on this
                        // same clock, so rxByte is complete when done is high.
                        busy <= 1'b0;
                        done <= 1'b1;
                        mosi <= 1'b1;
                    end else begin
                        // Mode 0: the next bit goes out on the falling edge.
                        bitCnt  <= bitCnt + 3'd1;
                        txRest  <= {txRest[5:0], 1'b0};
                        mosi    <= txRest[6];
                    end
                end
            end
        end
    end

endmodule
