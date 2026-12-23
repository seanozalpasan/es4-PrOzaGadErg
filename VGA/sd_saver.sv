/*
//---------------------------------------------
// File:    
// Author:  
// Description: 
//---------------------------------------------
*/

// Writes one drawing to its DRAWxx.BMP file on the SD card.
//
// The file is SECTORS consecutive sectors starting at fileLba (the files are
// contiguous, see fat32_locator.sv). Its bytes, in order:
//   0 .. 309       the constant BMP header (bmp_header.sv)
//   310 .. 43509   pixels, 1 byte each = the displayed 6-bit color (00RRGGBB).
//                  BMP rows go BOTTOM-UP: first row y = HEIGHT-1, last y = 0;
//                  each row x = 0 .. WIDTH-1.
//   43510 .. 43519 zero padding to fill the last sector (past the end of the
//                  file, but still inside the file's own cluster)
//
// Pixels come from a request/response port so the source may take any time:
//   pixReq (1 clk) with pixX/pixY  ->  pixValid (1 clk) with pixColor.
// In step 5 a test pattern answers; in step 6 the canvas memory will.
//
// Each sector is one sd_controller block write (CMD24): wrStart, then one
// byte per wrReq, then wrDone. A save takes ~85 x (0.5 ms transfer + the
// card's busy time), typically 0.1 - 0.5 s.
// If the card fails on the way (sdErr != 0), the save stops and `failed`
// pulses; the file then holds part new, part old data until the next save.

module sd_saver #(
    parameter int WIDTH  = 240,
    parameter int HEIGHT = 180
) (
    input  logic        clk,
    input  logic        rst,

    input  logic        start,      // 1-clk pulse, ignored while busy
    input  logic [31:0] fileLba,    // first sector of the file (held with start)
    output logic        busy,
    output logic        done,       // 1-clk pulse: whole file written
    output logic        failed,     // 1-clk pulse: card error, save aborted

    // to/from sd_controller
    input  logic        sdReady,
    input  logic [3:0]  sdErr,
    output logic        wrStart,
    output logic [31:0] wrLba,
    input  logic        wrReq,
    output logic [7:0]  wrData,
    output logic        wrValid,
    input  logic        wrDone,

    // pixel source
    output logic        pixReq,
    output logic [7:0]  pixX,
    output logic [7:0]  pixY,
    input  logic        pixValid,
    input  logic [5:0]  pixColor
);

    localparam int HEADER_BYTES = 310;
    localparam int FILE_BYTES   = HEADER_BYTES + WIDTH * HEIGHT;   // 43,510
    localparam int SECTORS      = (FILE_BYTES + 511) / 512;        // 85

    typedef enum logic [1:0] {S_IDLE, S_SEC_START, S_SEC_RUN} state_t;
    typedef enum logic [1:0] {P_HEADER, P_PIXELS, P_PAD} phase_t;

    state_t state;
    phase_t phase;

    logic [31:0] baseLba;
    logic [6:0]  sector;       // 0 .. SECTORS-1
    logic [8:0]  hdrIdx;       // 0 .. HEADER_BYTES-1
    logic        pixPending;   // waiting for pixValid

    // Header byte for the current position (combinational).
    logic [7:0] hdrByte;
    bmp_header #(.WIDTH(WIDTH), .HEIGHT(HEIGHT)) header (.offset(hdrIdx), .data(hdrByte));

    assign busy = (state != S_IDLE);

    always_ff @(posedge clk) begin
        if (rst) begin
            state      <= S_IDLE;
            phase      <= P_HEADER;
            baseLba    <= '0;
            sector     <= '0;
            hdrIdx     <= '0;
            pixPending <= 1'b0;
            pixX       <= '0;
            pixY       <= '0;
            pixReq     <= 1'b0;
            wrStart    <= 1'b0;
            wrLba      <= '0;
            wrData     <= '0;
            wrValid    <= 1'b0;
            done       <= 1'b0;
            failed     <= 1'b0;
        end else begin
            pixReq  <= 1'b0;          // pulses
            wrStart <= 1'b0;
            wrValid <= 1'b0;
            done    <= 1'b0;
            failed  <= 1'b0;

            case (state)
                S_IDLE:
                    if (start) begin
                        baseLba    <= fileLba;
                        sector     <= '0;
                        phase      <= P_HEADER;
                        hdrIdx     <= '0;
                        pixX       <= '0;
                        pixY       <= 8'(HEIGHT - 1);   // BMP: bottom row first
                        pixPending <= 1'b0;
                        state      <= S_SEC_START;
                    end

                S_SEC_START:
                    // Wait until the controller is free, then start this sector.
                    if (sdReady) begin
                        wrLba   <= baseLba + {25'd0, sector};
                        wrStart <= 1'b1;
                        state   <= S_SEC_RUN;
                    end

                default: begin  // S_SEC_RUN
                    // Serve one byte per wrReq, in file order.
                    if (wrReq) begin
                        case (phase)
                            P_HEADER: begin
                                wrData  <= hdrByte;
                                wrValid <= 1'b1;
                                hdrIdx  <= hdrIdx + 9'd1;
                                if (hdrIdx == 9'(HEADER_BYTES - 1)) phase <= P_PIXELS;
                            end
                            P_PIXELS: begin
                                pixReq     <= 1'b1;     // answer arrives as pixValid
                                pixPending <= 1'b1;
                            end
                            default: begin              // P_PAD
                                wrData  <= 8'h00;
                                wrValid <= 1'b1;
                            end
                        endcase
                    end

                    if (pixPending && pixValid) begin
                        pixPending <= 1'b0;
                        wrData     <= {2'b00, pixColor};
                        wrValid    <= 1'b1;
                        // Next pixel: left to right, then one row UP the screen.
                        if (pixX == 8'(WIDTH - 1)) begin
                            pixX <= '0;
                            if (pixY == 8'd0) phase <= P_PAD;
                            else              pixY  <= pixY - 8'd1;
                        end else begin
                            pixX <= pixX + 8'd1;
                        end
                    end

                    if (wrDone) begin
                        if (sector == 7'(SECTORS - 1)) begin
                            done  <= 1'b1;
                            state <= S_IDLE;
                        end else begin
                            sector <= sector + 7'd1;
                            state  <= S_SEC_START;
                        end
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
