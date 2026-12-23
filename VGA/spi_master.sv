/*
//---------------------------------------------
// File:    spi_master.sv
// Author:  Sean and Claude
// Description: sends and receives one byte at a time over SPI, which is how the FPGA talks to the SD card.
                Generates the SPI clock (SCK), and sends a byte on MOSI while reading one from MISO.
//---------------------------------------------
*/

// SPI mode 0, MSB first, one byte per `start`. To only read a byte, send 0xFF
// and look at rxByte.
//   - SCK idles low.
//   - The card samples MOSI on the rising edge of SCK.
//   - The card changes MISO just after the falling edge of SCK.
//
// SCK frequency = CLK_HZ / (2 * halfPeriod). It is an input because the card must
// be initialized at <= 400 kHz before switching to a faster clock.
//   At 25.175 MHz: halfPeriod 32 -> 393 kHz (init), 2 -> 6.3 MHz (fast).
//
// MISO is sampled just before SCK falls, to give the card the most time to settle.
// halfPeriod must be >= 2, because the synchronizer makes MISO 2 clocks old: with
// 1, it would be sampled right as it changes.
//
// CS is driven by sd_controller, since it stays low across many bytes.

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
