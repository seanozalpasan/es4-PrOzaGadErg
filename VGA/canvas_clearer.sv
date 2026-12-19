//---------------------------------------------
// File:    
// Author:  
// Description: deprecated file, was used before the
//              erase feature was implemented
//---------------------------------------------

// Clears one canvas file to white through the canvas host port: one write
// per pixel, row by row. About 43,200 x ~8 clocks = ~14 ms at 25 MHz, i.e.
// it looks instant. Only the chosen file is touched (canvas.sv's own clear
// sweep would wipe all 3 files at once).
//
// The cursor is not affected: it lives in the encoder counters, so the
// brush is still where it was afterwards.

module canvas_clearer #(
    parameter int WIDTH  = 240,
    parameter int HEIGHT = 180
) (
    input  logic       clk,
    input  logic       rst,
    input  logic       start,     // 1-clk pulse, ignored while busy
    output logic       busy,
    output logic       done,      // 1-clk pulse: whole file white

    // canvas host port (writes only, color = white)
    output logic       pixReq,
    output logic [7:0] pixX,
    output logic [7:0] pixY,
    input  logic       pixAck
);

    logic waiting;      // a write is in flight

    always_ff @(posedge clk) begin
        if (rst) begin
            busy    <= 1'b0;
            waiting <= 1'b0;
            done    <= 1'b0;
            pixReq  <= 1'b0;
            pixX    <= '0;
            pixY    <= '0;
        end else begin
            pixReq <= 1'b0;
            done   <= 1'b0;
            if (!busy) begin
                if (start) begin
                    busy    <= 1'b1;
                    pixX    <= '0;
                    pixY    <= '0;
                    pixReq  <= 1'b1;    // first pixel
                    waiting <= 1'b1;
                end
            end else if (waiting && pixAck) begin
                if (pixX == 8'(WIDTH - 1)) begin
                    pixX <= '0;
                    if (pixY == 8'(HEIGHT - 1)) begin
                        busy    <= 1'b0;    // that was the last pixel
                        waiting <= 1'b0;
                        done    <= 1'b1;
                    end else begin
                        pixY   <= pixY + 8'd1;
                        pixReq <= 1'b1;
                    end
                end else begin
                    pixX   <= pixX + 8'd1;
                    pixReq <= 1'b1;
                end
            end
        end
    end

endmodule
