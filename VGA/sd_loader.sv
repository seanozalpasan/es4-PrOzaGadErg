/*
//---------------------------------------------
// File:    
// Author:  
// Description: 
//---------------------------------------------
*/

// Loads one drawing from its DRAWxx.BMP file into a canvas file.
// The reverse of sd_saver.sv: the file is SECTORS consecutive sectors from
// fileLba (contiguous, see fat32_locator.sv), read with sd_controller block
// reads (CMD17), and each pixel byte becomes one canvas host-port write.
//
// File layout (same as sd_saver.sv):
//   0 .. 309       BMP header: must match bmp_header.sv EXACTLY. If any byte
//                  differs (e.g. the file was edited on the laptop), no pixel is
//                  written: the canvas keeps what it had and `badFile` pulses.
//                  The header arrives before the first pixel, so this check
//                  is complete before anything is written.
//   310 .. 43509   pixels, bottom row first, each row left to right;
//                  the byte is the displayed color 00RRGGBB (top bits ignored)
//   the rest       padding (ignored)
//
// Timing: block reads have no back-pressure: a byte arrives every ~35 clocks
// at the fast SPI speed. A canvas write takes at most ~8 clocks (one 4-clock
// memory slot plus the address pipeline), so each write finishes long before
// the next byte. If a byte ever arrived while a write was still pending, that
// would be a design error: the load stops and `failed` pulses (never silent).
//
// If the card fails (sdErr != 0) the load stops and `failed` pulses; the
// canvas then holds part of the new drawing.

module sd_loader #(
    parameter int WIDTH  = 240,
    parameter int HEIGHT = 180
) (
    input  logic        clk,
    input  logic        rst,

    input  logic        start,      // 1-clk pulse, ignored while busy
    input  logic [31:0] fileLba,    // first sector of the file (held with start)
    output logic        busy,
    output logic        done,       // 1-clk pulse: drawing loaded
    output logic        badFile,    // 1-clk pulse: header wrong, canvas untouched
    output logic        failed,     // 1-clk pulse: card error (or overrun), stopped

    // to/from sd_controller (read port)
    input  logic        sdReady,
    input  logic [3:0]  sdErr,
    output logic        rdStart,
    output logic [31:0] rdLba,
    input  logic [7:0]  rdData,
    input  logic        rdValid,
    input  logic        rdDone,

    // canvas host port (writes only)
    output logic        pixReq,     // 1-clk pulse: write pixColor at (pixX, pixY)
    output logic [7:0]  pixX,
    output logic [7:0]  pixY,
    output logic [5:0]  pixColor,
    input  logic        pixAck      // 1-clk pulse: write done
);

    localparam int HEADER_BYTES = 310;
    localparam int FILE_BYTES   = HEADER_BYTES + WIDTH * HEIGHT;   // 43,510
    localparam int SECTORS      = (FILE_BYTES + 511) / 512;        // 85

    typedef enum logic [1:0] {S_IDLE, S_SEC_START, S_SEC_RUN, S_FINISH} state_t;
    typedef enum logic [1:0] {P_HEADER, P_PIXELS, P_PAD} phase_t;

    state_t state;
    phase_t phase;

    logic [31:0] baseLba;
    logic [6:0]  sector;        // 0 .. SECTORS-1
    logic [8:0]  hdrIdx;        // 0 .. HEADER_BYTES-1
    logic        headerOk;      // no mismatch so far
    logic        writePending;  // canvas write in flight
    logic [7:0]  nextX, nextY;  // where the next pixel byte goes

    // Expected header byte at hdrIdx (combinational).
    logic [7:0] hdrByte;
    bmp_header #(.WIDTH(WIDTH), .HEIGHT(HEIGHT)) header (.offset(hdrIdx), .data(hdrByte));

    assign busy = (state != S_IDLE);

    always_ff @(posedge clk) begin
        if (rst) begin
            state        <= S_IDLE;
            phase        <= P_HEADER;
            baseLba      <= '0;
            sector       <= '0;
            hdrIdx       <= '0;
            headerOk     <= 1'b1;
            writePending <= 1'b0;
            nextX        <= '0;
            nextY        <= '0;
            pixX         <= '0;
            pixY         <= '0;
            pixColor     <= '0;
            pixReq       <= 1'b0;
            rdStart      <= 1'b0;
            rdLba        <= '0;
            done         <= 1'b0;
            badFile      <= 1'b0;
            failed       <= 1'b0;
        end else begin
            pixReq  <= 1'b0;          // pulses
            rdStart <= 1'b0;
            done    <= 1'b0;
            badFile <= 1'b0;
            failed  <= 1'b0;

            if (pixAck) writePending <= 1'b0;

            case (state)
                S_IDLE:
                    if (start) begin
                        baseLba      <= fileLba;
                        sector       <= '0;
                        phase        <= P_HEADER;
                        hdrIdx       <= '0;
                        headerOk     <= 1'b1;
                        writePending <= 1'b0;
                        nextX        <= '0;
                        nextY        <= 8'(HEIGHT - 1);   // BMP: bottom row first
                        state        <= S_SEC_START;
                    end

                S_SEC_START:
                    if (sdReady) begin
                        rdLba   <= baseLba + {25'd0, sector};
                        rdStart <= 1'b1;
                        state   <= S_SEC_RUN;
                    end

                S_SEC_RUN: begin
                    if (rdValid) begin
                        case (phase)
                            P_HEADER: begin
                                if (rdData != hdrByte) headerOk <= 1'b0;
                                hdrIdx <= hdrIdx + 9'd1;
                                if (hdrIdx == 9'(HEADER_BYTES - 1)) phase <= P_PIXELS;
                            end
                            P_PIXELS: begin
                                // Only write if the whole header matched.
                                if (headerOk && writePending && !pixAck) begin
                                    failed <= 1'b1;            // overrun: see header comment
                                    state  <= S_IDLE;
                                end else if (headerOk) begin
                                    pixX         <= nextX;
                                    pixY         <= nextY;
                                    pixColor     <= rdData[5:0];
                                    pixReq       <= 1'b1;
                                    writePending <= 1'b1;
                                end
                                // Next pixel: left to right, then one row UP the screen.
                                if (nextX == 8'(WIDTH - 1)) begin
                                    nextX <= '0;
                                    if (nextY == 8'd0) phase <= P_PAD;
                                    else               nextY <= nextY - 8'd1;
                                end else begin
                                    nextX <= nextX + 8'd1;
                                end
                            end
                            default: ;   // P_PAD: ignore
                        endcase
                    end

                    if (rdDone) begin
                        // A bad header is known after sector 0: stop there.
                        if (!headerOk || sector == 7'(SECTORS - 1)) begin
                            state <= S_FINISH;
                        end else begin
                            sector <= sector + 7'd1;
                            state  <= S_SEC_START;
                        end
                    end
                end

                default: begin  // S_FINISH: wait for the last canvas write, then report
                    if (!writePending || pixAck) begin
                        if (headerOk) done    <= 1'b1;
                        else          badFile <= 1'b1;
                        state <= S_IDLE;
                    end
                end
            endcase

            // Card failure: give up (sd_controller re-initializes the card).
            if (state != S_IDLE && sdErr != 4'd0) begin
                failed <= 1'b1;
                state  <= S_IDLE;
            end
        end
    end

endmodule
