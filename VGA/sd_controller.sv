/*
//---------------------------------------------
// File:    
// Author:  
// Description: 
//---------------------------------------------
*/

// SD card controller, SPI mode.
//   Step 2: power-up + initialization.
//   Step 3: single-block read (CMD17), streamed out one byte at a time.
//   Step 5: single-block write (CMD24), bytes fetched one at a time.
//
// Init sequence (SD Physical Layer spec, SPI mode), all at <= 400 kHz:
//   1. Wait >= 1 ms after power-up, then send >= 74 clocks with CS HIGH
//      (10 bytes of 0xFF = 80 clocks). This wakes the card's SPI logic.
//   2. CMD0  GO_IDLE_STATE        -> R1 must be 0x01 (idle). This is what puts
//      the card in SPI mode (CS is low while it is sent).
//   3. CMD8  SEND_IF_COND 0x1AA   -> R1 0x01 + 4 bytes; the last 12 bits must
//      echo 0x1AA. Old v1 cards answer "illegal command": not supported.
//   4. CMD55 + ACMD41 (HCS bit)   -> repeat until R1 = 0x00 (card finished
//      its internal power-up). Gives up after ACMD41_TIMEOUT_US.
//   5. CMD58 READ_OCR             -> R1 0x00 + 4 OCR bytes. Bit 31 = power-up
//      done, bit 30 (CCS) = 1 means SDHC/SDXC (block addressing). Our 32 GB card
//      must be SDHC; byte-addressed (SDSC) cards are rejected.
//   Then SCK switches to the fast speed and `ready` goes high.
//
// Block read (only accepted while `ready`):
//   pulse rdStart with rdLba -> CMD17 (argument = sector number, since SDHC
//   uses block addressing) -> R1 0x00 -> poll until the data token 0xFE
//   -> 512 data bytes -> 2 CRC bytes (ignored).
//   Each data byte comes out on rdData with a 1-clock rdValid pulse, in order
//   (byte 0 first). There is no back-pressure: the receiver must take each
//   byte when rdValid is high (one byte every ~35 clocks at the fast speed).
//   rdDone pulses once the whole block arrived. `ready` is low meanwhile.
//
// Block write (only accepted while `ready`; a read request wins if both come):
//   pulse wrStart with wrLba -> CMD24 -> R1 0x00 -> one 0xFF gap -> token 0xFE
//   -> 512 data bytes -> 2 CRC bytes (0xFF; not checked in SPI mode)
//   -> data response xxx0_0101 = accepted -> card busy (MISO reads 0x00)
//   until it has written the block to flash -> done.
//   Bytes are fetched with a handshake, so the source may take any time:
//   the controller pulses wrReq ("next byte please"); the source answers with
//   wrValid (1 clk) + wrData. Exactly 512 requests per block, in order.
//   wrDone pulses once the card has stored the block.
//
// Every command is: CS low, 6 bytes out, poll with 0xFF until a byte with
// MSB 0 comes back (R1, at most R1_POLL_MAX bytes), read any extra response
// bytes (and, for CMD17, the data block), then CS high and one more 0xFF
// byte (the card needs clocks after CS goes high to release MISO).
//
// On any failure, errCode says which stage failed (also the LED blink count):
//   1 = CMD0: no answer (no card, wiring, power)
//   2 = CMD8: bad answer (old v1 card, or a garbled reply)
//   3 = CMD55/ACMD41: bad answer or the card never finished power-up
//   4 = CMD58: bad answer, or not an SDHC card
//   5 = block read failed (CMD17 rejected, error token, or no data in time;
//       this is also what pulling the card out looks like)
//   (6-9 are used by fat32_locator for filesystem problems.)
//  10 = block write failed (CMD24 rejected, data rejected, or busy too long)
// After an error it waits RETRY_US and starts over from power-up, so
// plugging a card in later recovers without a reset. errCode stays set until
// an init succeeds.

module sd_controller #(
    parameter int CLK_HZ            = 25_175_000,
    parameter int SLOW_HZ           = 400_000,    // init clock limit (spec max)
    parameter int FAST_HALF         = 2,          // SCK half period after init, in clks
                                                  // 2 -> CLK_HZ/4 = 6.3 MHz (minimum 2, see spi_master)
    parameter int POWERUP_US        = 2_000,      // wait before the first clocks (spec: >= 1 ms)
    parameter int ACMD41_TIMEOUT_US = 1_000_000,  // spec: cards finish within 1 s
    parameter int READ_TIMEOUT_US   = 250_000,    // wait for the data token (spec: 100 ms)
    parameter int WRITE_TIMEOUT_US  = 500_000,    // card busy after a write (spec: 250 ms)
    parameter int RETRY_US          = 1_000_000,  // pause before trying again after an error
    parameter int R1_POLL_MAX       = 10          // bytes to wait for R1 (spec: at most 8)
) (
    input  logic        clk,
    input  logic        rst,       // active-high, synchronous
    output logic        sdCs,      // active low
    output logic        sdSck,
    output logic        sdMosi,
    input  logic        sdMiso,
    output logic        ready,     // initialized and idle: may start a read
    output logic [3:0]  errCode,   // 0 = no error; see table above

    input  logic        rdStart,   // 1-clk pulse, only acted on while ready
    input  logic [31:0] rdLba,     // sector number to read (held with rdStart)
    output logic [7:0]  rdData,    // one byte of the block ...
    output logic        rdValid,   // ... valid for this 1-clk pulse
    output logic        rdDone,    // 1-clk pulse: all 512 bytes delivered

    input  logic        wrStart,   // 1-clk pulse, only acted on while ready
    input  logic [31:0] wrLba,     // sector number to write (held with wrStart)
    output logic        wrReq,     // 1-clk pulse: present the next byte
    input  logic [7:0]  wrData,    // ... the byte,
    input  logic        wrValid,   // ... valid for this 1-clk pulse
    output logic        wrDone     // 1-clk pulse: the card stored the block
);

    // ---------------- constants ----------------
    localparam int DIV_WIDTH = 6;
    // Round UP so the init clock is never faster than SLOW_HZ.
    localparam int SLOW_HALF = (CLK_HZ + 2 * SLOW_HZ - 1) / (2 * SLOW_HZ);

    localparam int CLKS_PER_US   = CLK_HZ / 1_000_000;
    localparam int POWERUP_CLKS  = CLKS_PER_US * POWERUP_US;
    localparam int ACMD41_CLKS   = CLKS_PER_US * ACMD41_TIMEOUT_US;
    localparam int READ_CLKS     = CLKS_PER_US * READ_TIMEOUT_US;
    localparam int WRITE_CLKS    = CLKS_PER_US * WRITE_TIMEOUT_US;
    localparam int RETRY_CLKS    = CLKS_PER_US * RETRY_US;
    localparam int MAX_A         = (ACMD41_CLKS > RETRY_CLKS) ? ACMD41_CLKS : RETRY_CLKS;
    localparam int MAX_B         = (READ_CLKS > WRITE_CLKS) ? READ_CLKS : WRITE_CLKS;
    localparam int MAX_WAIT_CLKS = (MAX_A > MAX_B) ? MAX_A : MAX_B;
    localparam int TIMER_WIDTH   = $clog2(MAX_WAIT_CLKS + 1);

    localparam int DUMMY_BYTES = 10;    // 80 clocks with CS high (spec: >= 74)
    localparam int BLOCK_BYTES = 512;

    localparam logic [3:0] ERR_NONE   = 4'd0;
    localparam logic [3:0] ERR_CMD0   = 4'd1;
    localparam logic [3:0] ERR_CMD8   = 4'd2;
    localparam logic [3:0] ERR_ACMD41 = 4'd3;
    localparam logic [3:0] ERR_CMD58  = 4'd4;
    localparam logic [3:0] ERR_READ   = 4'd5;
    localparam logic [3:0] ERR_WRITE  = 4'd10;

    localparam logic [7:0] DATA_TOKEN = 8'hFE;   // "data block starts now" (both directions)

    // ---------------- SPI byte engine ----------------
    logic                 spiStart, spiDone;
    logic [7:0]           spiTx, spiRx;
    logic [DIV_WIDTH-1:0] halfPeriod;

    spi_master #(.DIV_WIDTH(DIV_WIDTH)) spi (
        .clk(clk), .rst(rst), .halfPeriod(halfPeriod), .start(spiStart),
        .txByte(spiTx), .rxByte(spiRx), .done(spiDone),
        /* verilator lint_off PINCONNECTEMPTY */
        .busy(),   // not needed: `waiting` below tracks the byte in flight
        /* verilator lint_on PINCONNECTEMPTY */
        .sck(sdSck), .mosi(sdMosi), .miso(sdMiso));

    // ---------------- state ----------------
    // Main FSM. ISSUE..END run one command; CHECK decides what comes next
    // based on which step (`step`) the command belonged to.
    typedef enum logic [4:0] {
        ST_POWERUP,   // CS high, wait POWERUP_US
        ST_DUMMY,     // CS high, 10 x 0xFF
        ST_ISSUE,     // load the 6 command bytes for `step`, CS low
        ST_SEND,      // send the 6 command bytes
        ST_R1,        // send 0xFF until R1 arrives (or give up)
        ST_EXTRA,     // read the extra response bytes (R7 / OCR)
        ST_TOKEN,     // CMD17: poll until the data token (or give up)
        ST_DATA,      // CMD17: 512 data bytes, then 2 CRC bytes
        ST_WR_GAP,    // CMD24: one 0xFF before the token
        ST_WR_TOKEN,  // CMD24: send the data token 0xFE
        ST_WR_DATA,   // CMD24: fetch + send 512 bytes, then 2 CRC bytes
        ST_WR_RESP,   // CMD24: read the data response (accepted?)
        ST_WR_BUSY,   // CMD24: wait while the card programs flash (0x00)
        ST_END,       // CS high + one 0xFF
        ST_CHECK,     // judge the response, pick the next step
        ST_READY,     // initialized: wait for a read or write request
        ST_ERROR      // wait RETRY_US, then start over
    } state_t;

    typedef enum logic [2:0] {
        STEP_CMD0, STEP_CMD8, STEP_CMD55, STEP_ACMD41, STEP_CMD58, STEP_CMD17, STEP_CMD24
    } step_t;

    state_t state;
    step_t  step;

    logic                   waiting;     // a byte is in flight in the SPI engine
    logic [47:0]            cmdShift;    // command bytes still to send, first in [47:40]
    logic [9:0]             byteCnt;     // bytes sent/polled/received in the current state
    logic [2:0]             extraLeft;   // extra response bytes still to read
    logic [7:0]             r1;          // R1 response (0xFF = no answer)
    logic                   dataOk;      // CMD17: block arrived / CMD24: block stored
    logic                   fetching;    // CMD24: wrReq sent, waiting for wrValid
    logic [31:0]            lba;         // CMD17/CMD24 argument, latched from rdLba/wrLba
    // Extra response bytes, first byte in [31:24]. OCR bits 29:24 (reserved,
    // UHS-II, voltage switch) are never checked, hence the lint_off.
    /* verilator lint_off UNUSEDSIGNAL */
    logic [31:0]            resp;
    /* verilator lint_on UNUSEDSIGNAL */
    logic [TIMER_WIDTH-1:0] timer;       // clocks since it was last cleared (saturates)

    // The 6-byte command frame for each step: {0x40 | index, argument, CRC7 + stop bit}.
    // The card only checks the CRC for CMD0 and CMD8 in SPI mode; 0x01 elsewhere.
    function automatic logic [47:0] cmdFrame(input step_t s, input logic [31:0] arg);
        case (s)
            STEP_CMD0:   cmdFrame = {8'h40, 32'h0000_0000, 8'h95};
            STEP_CMD8:   cmdFrame = {8'h48, 32'h0000_01AA, 8'h87};  // 2.7-3.6 V, check pattern AA
            STEP_CMD55:  cmdFrame = {8'h77, 32'h0000_0000, 8'h01};
            STEP_ACMD41: cmdFrame = {8'h69, 32'h4000_0000, 8'h01};  // HCS: we support SDHC
            STEP_CMD58:  cmdFrame = {8'h7A, 32'h0000_0000, 8'h01};
            STEP_CMD17:  cmdFrame = {8'h51, arg,           8'h01};  // READ_SINGLE_BLOCK
            default:     cmdFrame = {8'h58, arg,           8'h01};  // CMD24 WRITE_BLOCK
        endcase
    endfunction

    // How many bytes follow R1: CMD8 (R7) and CMD58 (R3) send 4 more.
    function automatic logic [2:0] extraBytes(input step_t s);
        extraBytes = (s == STEP_CMD8 || s == STEP_CMD58) ? 3'd4 : 3'd0;
    endfunction

    // Judge the response of the command that just finished (used in ST_CHECK).
    logic  checkOk;    // response is what this step expects
    step_t nextStep;   // command to send next if it is
    always_comb begin
        checkOk  = 1'b0;
        nextStep = step;
        case (step)
            STEP_CMD0: begin
                checkOk  = (r1 == 8'h01);                         // idle state
                nextStep = STEP_CMD8;
            end
            STEP_CMD8: begin
                checkOk  = (r1 == 8'h01) && (resp[11:0] == 12'h1AA); // voltage ok + echo
                nextStep = STEP_CMD55;
            end
            STEP_CMD55: begin
                checkOk  = (r1[7:1] == 7'd0);                     // 0x01 or 0x00, no error bits
                nextStep = STEP_ACMD41;
            end
            STEP_ACMD41: begin
                if (r1 == 8'h00) begin                            // power-up finished
                    checkOk  = 1'b1;
                    nextStep = STEP_CMD58;
                end else begin                                    // still busy: ask again,
                    checkOk  = (r1 == 8'h01) && (timer < TIMER_WIDTH'(ACMD41_CLKS));
                    nextStep = STEP_CMD55;                        // unless out of time
                end
            end
            STEP_CMD58: begin
                checkOk  = (r1 == 8'h00) && resp[31] && resp[30]; // powered up + SDHC (CCS)
            end
            default: begin                                        // STEP_CMD17 / CMD24
                checkOk  = (r1 == 8'h00) && dataOk;
            end
        endcase
    end

    // Which error code a failure at each step reports.
    function automatic logic [3:0] stepErr(input step_t s);
        case (s)
            STEP_CMD0:               stepErr = ERR_CMD0;
            STEP_CMD8:               stepErr = ERR_CMD8;
            STEP_CMD55, STEP_ACMD41: stepErr = ERR_ACMD41;
            STEP_CMD58:              stepErr = ERR_CMD58;
            STEP_CMD17:              stepErr = ERR_READ;
            default:                 stepErr = ERR_WRITE;
        endcase
    endfunction

    assign ready = (state == ST_READY);

    always_ff @(posedge clk) begin
        if (rst) begin
            state      <= ST_POWERUP;
            step       <= STEP_CMD0;
            sdCs       <= 1'b1;
            halfPeriod <= DIV_WIDTH'(SLOW_HALF);
            spiStart   <= 1'b0;
            spiTx      <= 8'hFF;
            waiting    <= 1'b0;
            cmdShift   <= '0;
            byteCnt    <= '0;
            extraLeft  <= '0;
            r1         <= 8'hFF;
            dataOk     <= 1'b0;
            lba        <= '0;
            resp       <= '0;
            timer      <= '0;
            errCode    <= ERR_NONE;
            rdData     <= '0;
            rdValid    <= 1'b0;
            rdDone     <= 1'b0;
            wrReq      <= 1'b0;
            wrDone     <= 1'b0;
            fetching   <= 1'b0;
        end else begin
            spiStart <= 1'b0;                        // defaults: pulses last 1 clock
            rdValid  <= 1'b0;
            rdDone   <= 1'b0;
            wrReq    <= 1'b0;
            wrDone   <= 1'b0;
            if (timer != '1) timer <= timer + 1'b1;  // free-running, saturating

            case (state)
                ST_POWERUP: begin
                    sdCs       <= 1'b1;
                    halfPeriod <= DIV_WIDTH'(SLOW_HALF);
                    if (timer >= TIMER_WIDTH'(POWERUP_CLKS)) begin
                        byteCnt <= '0;
                        state   <= ST_DUMMY;
                    end
                end

                ST_DUMMY: begin
                    if (!waiting) begin
                        spiTx    <= 8'hFF;
                        spiStart <= 1'b1;
                        waiting  <= 1'b1;
                    end else if (spiDone) begin
                        waiting <= 1'b0;
                        byteCnt <= byteCnt + 10'd1;
                        if (byteCnt == 10'(DUMMY_BYTES - 1)) begin
                            step  <= STEP_CMD0;
                            state <= ST_ISSUE;
                        end
                    end
                end

                ST_ISSUE: begin
                    sdCs      <= 1'b0;
                    cmdShift  <= cmdFrame(step, lba);
                    extraLeft <= extraBytes(step);
                    byteCnt   <= '0;
                    r1        <= 8'hFF;
                    dataOk    <= 1'b0;
                    fetching  <= 1'b0;
                    if (step == STEP_CMD17) timer <= '0;   // start the data-token timeout
                    state     <= ST_SEND;
                end

                ST_SEND: begin
                    if (!waiting) begin
                        spiTx    <= cmdShift[47:40];
                        spiStart <= 1'b1;
                        waiting  <= 1'b1;
                    end else if (spiDone) begin
                        waiting  <= 1'b0;
                        cmdShift <= {cmdShift[39:0], 8'h00};
                        byteCnt  <= byteCnt + 10'd1;
                        if (byteCnt == 10'd5) begin
                            byteCnt <= '0;
                            state   <= ST_R1;
                        end
                    end
                end

                ST_R1: begin
                    if (!waiting) begin
                        spiTx    <= 8'hFF;
                        spiStart <= 1'b1;
                        waiting  <= 1'b1;
                    end else if (spiDone) begin
                        waiting <= 1'b0;
                        byteCnt <= byteCnt + 10'd1;
                        if (!spiRx[7]) begin
                            // A response byte always has MSB 0.
                            r1 <= spiRx;
                            if (step == STEP_CMD17 && spiRx == 8'h00)      state <= ST_TOKEN;
                            else if (step == STEP_CMD24 && spiRx == 8'h00) state <= ST_WR_GAP;
                            else if (extraLeft != 0)                       state <= ST_EXTRA;
                            else                                      state <= ST_END;
                        end else if (byteCnt == 10'(R1_POLL_MAX - 1)) begin
                            state <= ST_END;   // no answer: r1 stays 0xFF
                        end
                    end
                end

                ST_EXTRA: begin
                    if (!waiting) begin
                        spiTx    <= 8'hFF;
                        spiStart <= 1'b1;
                        waiting  <= 1'b1;
                    end else if (spiDone) begin
                        waiting   <= 1'b0;
                        resp      <= {resp[23:0], spiRx};
                        extraLeft <= extraLeft - 3'd1;
                        if (extraLeft == 3'd1) state <= ST_END;
                    end
                end

                ST_TOKEN: begin
                    // The card sends 0xFF while it fetches the data, then 0xFE.
                    // Anything else is an error token (e.g. 0x08 = out of range).
                    if (!waiting) begin
                        spiTx    <= 8'hFF;
                        spiStart <= 1'b1;
                        waiting  <= 1'b1;
                    end else if (spiDone) begin
                        waiting <= 1'b0;
                        if (spiRx == DATA_TOKEN) begin
                            byteCnt <= '0;
                            state   <= ST_DATA;
                        end else if (spiRx != 8'hFF || timer >= TIMER_WIDTH'(READ_CLKS)) begin
                            state <= ST_END;   // error token or timeout: dataOk stays 0
                        end
                    end
                end

                ST_DATA: begin
                    // Bytes 0..511 are data, 512..513 are the CRC (ignored).
                    if (!waiting) begin
                        spiTx    <= 8'hFF;
                        spiStart <= 1'b1;
                        waiting  <= 1'b1;
                    end else if (spiDone) begin
                        waiting <= 1'b0;
                        byteCnt <= byteCnt + 10'd1;
                        if (byteCnt < 10'(BLOCK_BYTES)) begin
                            rdData  <= spiRx;
                            rdValid <= 1'b1;
                        end
                        if (byteCnt == 10'(BLOCK_BYTES + 1)) begin
                            dataOk <= 1'b1;
                            state  <= ST_END;
                        end
                    end
                end

                ST_WR_GAP, ST_WR_TOKEN: begin
                    // One 0xFF byte of gap after R1, then the data token.
                    if (!waiting) begin
                        spiTx    <= (state == ST_WR_GAP) ? 8'hFF : DATA_TOKEN;
                        spiStart <= 1'b1;
                        waiting  <= 1'b1;
                    end else if (spiDone) begin
                        waiting <= 1'b0;
                        byteCnt <= '0;
                        if (state == ST_WR_GAP) state <= ST_WR_TOKEN;
                        else                    state <= ST_WR_DATA;
                    end
                end

                ST_WR_DATA: begin
                    // Bytes 0..511: ask the source for each byte, then send it.
                    // Bytes 512, 513: CRC (0xFF, the card ignores it in SPI mode).
                    if (!waiting) begin
                        if (byteCnt >= 10'(BLOCK_BYTES)) begin
                            spiTx    <= 8'hFF;
                            spiStart <= 1'b1;
                            waiting  <= 1'b1;
                        end else if (!fetching) begin
                            wrReq    <= 1'b1;
                            fetching <= 1'b1;
                        end else if (wrValid) begin
                            spiTx    <= wrData;
                            spiStart <= 1'b1;
                            waiting  <= 1'b1;
                            fetching <= 1'b0;
                        end
                    end else if (spiDone) begin
                        waiting <= 1'b0;
                        byteCnt <= byteCnt + 10'd1;
                        if (byteCnt == 10'(BLOCK_BYTES + 1)) begin
                            byteCnt <= '0;
                            state   <= ST_WR_RESP;
                        end
                    end
                end

                ST_WR_RESP: begin
                    // Data response: the first byte of the form xxx0_sss1.
                    // sss = 010 accepted; 101 CRC error; 110 write error.
                    if (!waiting) begin
                        spiTx    <= 8'hFF;
                        spiStart <= 1'b1;
                        waiting  <= 1'b1;
                    end else if (spiDone) begin
                        waiting <= 1'b0;
                        byteCnt <= byteCnt + 10'd1;
                        if ((spiRx & 8'h11) == 8'h01) begin
                            if (spiRx[3:1] == 3'b010) begin
                                timer <= '0;           // start the busy timeout
                                state <= ST_WR_BUSY;
                            end else begin
                                state <= ST_END;       // rejected: dataOk stays 0
                            end
                        end else if (byteCnt == 10'(R1_POLL_MAX - 1)) begin
                            state <= ST_END;           // no response
                        end
                    end
                end

                ST_WR_BUSY: begin
                    // The card holds MISO low (reads 0x00) while it programs flash.
                    if (!waiting) begin
                        spiTx    <= 8'hFF;
                        spiStart <= 1'b1;
                        waiting  <= 1'b1;
                    end else if (spiDone) begin
                        waiting <= 1'b0;
                        if (spiRx != 8'h00) begin
                            dataOk <= 1'b1;            // stored
                            state  <= ST_END;
                        end else if (timer >= TIMER_WIDTH'(WRITE_CLKS)) begin
                            state <= ST_END;           // stuck busy
                        end
                    end
                end

                ST_END: begin
                    if (!waiting) begin
                        sdCs     <= 1'b1;      // deselect, then 8 more clocks
                        spiTx    <= 8'hFF;
                        spiStart <= 1'b1;
                        waiting  <= 1'b1;
                    end else if (spiDone) begin
                        waiting <= 1'b0;
                        state   <= ST_CHECK;
                    end
                end

                ST_CHECK: begin
                    if (!checkOk) begin
                        errCode <= stepErr(step);
                        timer   <= '0;              // start the retry pause
                        state   <= ST_ERROR;
                    end else if (step == STEP_CMD58) begin
                        errCode    <= ERR_NONE;     // initialized
                        halfPeriod <= DIV_WIDTH'(FAST_HALF);
                        state      <= ST_READY;
                    end else if (step == STEP_CMD17) begin
                        rdDone <= 1'b1;             // block delivered
                        state  <= ST_READY;
                    end else if (step == STEP_CMD24) begin
                        wrDone <= 1'b1;             // block stored
                        state  <= ST_READY;
                    end else begin
                        if (step == STEP_CMD8) timer <= '0;  // start the ACMD41 timeout
                        step  <= nextStep;
                        state <= ST_ISSUE;
                    end
                end

                ST_READY: begin
                    sdCs <= 1'b1;
                    if (rdStart) begin
                        lba   <= rdLba;
                        step  <= STEP_CMD17;
                        state <= ST_ISSUE;
                    end else if (wrStart) begin
                        lba   <= wrLba;
                        step  <= STEP_CMD24;
                        state <= ST_ISSUE;
                    end
                end

                default: begin  // ST_ERROR
                    sdCs <= 1'b1;
                    if (timer >= TIMER_WIDTH'(RETRY_CLKS)) begin
                        timer <= '0;
                        state <= ST_POWERUP;
                    end
                end
            endcase
        end
    end

endmodule
