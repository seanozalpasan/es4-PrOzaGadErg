// Shake-To-Erase: one "fade" pass over the canvas on screen, through the
// canvas host port (like canvas_clearer). Each pass makes every pixel one
// step whiter: each 2-bit color channel goes up by 1 and stops at 3.
//     red 110000 -> 110101 -> 111010 -> 111111 (white)
// So 3 passes turn any drawing all white (= a blank canvas).
//
// Per pixel: read it, and if fading changes it, write it back. White pixels
// are left alone, so a blank canvas costs only the reads. Worst case about
// 43,200 x 2 accesses x ~8 clocks = ~28 ms at 25 MHz; a fade step comes at
// most ~3 times a second (hard shake), so the pass is always done long before
// the next one.
//
// Rows go bottom to top. That order doesn't matter for the fade, but the
// shift-down pass (added later) needs it: it copies each row into the row
// below, so the row below must be finished before its source is overwritten.
//
// One step can wait: a fadeStep that arrives while a pass runs, or while the
// host port is used by something else (canStart low), is held and runs as
// soon as possible. More than one held step is dropped; at ~3 steps/s that
// never happens in practice.

module canvas_eraser #(
    parameter int WIDTH  = 240,
    parameter int HEIGHT = 180
) (
    input  logic       clk,
    input  logic       rst,
    input  logic       fadeStep,   // 1-clk pulse (imu_top erase_step): one fade pass
    input  logic       canStart,   // nothing else is using the host port
    output logic       starting,   // a pass starts this clock (combinational)
    output logic       busy,
    output logic       done,       // 1-clk pulse: pass finished
    output logic       changed,    // with done: the pass changed at least one pixel

    // canvas host port (reads and writes)
    output logic       pixReq,
    output logic       pixWe,
    output logic [7:0] pixX,
    output logic [7:0] pixY,
    output logic [5:0] pixWdata,
    input  logic       pixAck,
    input  logic [5:0] pixRdata
);

    // One step whiter: every 2-bit channel +1, saturating at 3.
    function automatic logic [5:0] fadeToWhite(input logic [5:0] c);
        for (int ch = 0; ch < 3; ch++)
            fadeToWhite[2*ch +: 2] = (c[2*ch +: 2] == 2'd3) ? 2'd3 : c[2*ch +: 2] + 2'd1;
    endfunction

    logic [5:0] faded;
    assign faded = fadeToWhite(pixRdata);

    // A held step. Cleared when its pass starts.
    logic pending;
    assign starting = (fadeStep || pending) && !busy && canStart;

    logic writing;      // the access in flight is the write-back (else a read)
    logic anyChange;    // this pass has written something

    always_ff @(posedge clk) begin
        if (rst) begin
            pending   <= 1'b0;
            busy      <= 1'b0;
            done      <= 1'b0;
            changed   <= 1'b0;
            pixReq    <= 1'b0;
            pixWe     <= 1'b0;
            writing   <= 1'b0;
            anyChange <= 1'b0;
            pixX      <= '0;
            pixY      <= '0;
            pixWdata  <= '0;
        end else begin
            pixReq <= 1'b0;
            done   <= 1'b0;

            if (starting)      pending <= 1'b0;
            else if (fadeStep) pending <= 1'b1;   // busy or port in use: hold it

            if (starting) begin
                busy      <= 1'b1;
                anyChange <= 1'b0;
                pixX      <= '0;
                pixY      <= 8'(HEIGHT - 1);      // bottom row first (see header)
                pixWe     <= 1'b0;                // first access: read
                writing   <= 1'b0;
                pixReq    <= 1'b1;
            end else if (busy && pixAck) begin
                if (!writing && faded != pixRdata) begin
                    // Read done and the pixel needs fading: write it back.
                    pixWdata  <= faded;
                    pixWe     <= 1'b1;
                    writing   <= 1'b1;
                    anyChange <= 1'b1;
                    pixReq    <= 1'b1;
                end else begin
                    // Pixel finished (written, or already white): next one.
                    pixWe   <= 1'b0;
                    writing <= 1'b0;
                    if (pixX == 8'(WIDTH - 1)) begin
                        pixX <= '0;
                        if (pixY == 8'd0) begin
                            busy    <= 1'b0;      // top row done: pass over
                            done    <= 1'b1;
                            changed <= anyChange;
                        end else begin
                            pixY   <= pixY - 8'd1;
                            pixReq <= 1'b1;
                        end
                    end else begin
                        pixX   <= pixX + 8'd1;
                        pixReq <= 1'b1;
                    end
                end
            end
        end
    end

endmodule
