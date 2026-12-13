// Canvas area: 480x360 screen pixels, drawn as 2x2 blocks -> a 240x180 grid.
//
// STEP 1 BASELINE (temporary): no memory yet. The canvas is plain white and
// the brush (a filled circle of radius thiccness+1 around the cursor) is drawn
// live in the selected color, so the cursor/color/thickness knobs can be checked.
// Strokes do NOT stay yet. Step 2 replaces the white background with the SPRAM
// canvas memory (3 save files, pen always down); the brush test below stays.
//
// Why the RAM was removed for now: ramdp asked for 129,600 x 6 bits of block
// RAM, but the iCE40UP5K has only 30 x 4 Kbit = 120 Kbit of it. Place-and-route
// failed ("no BELs remaining ... ICESTORM_RAM"), so no new bitstream was built.
//
// Timing: the old brush test (subtract, two 11x11 multiplies, add, compare)
// took ~60 ns, longer than one 39.7 ns pixel clock. Now:
//   - The radius is at most 8, so if |dx| >= 8 or |dy| >= 8 the pixel is
//     outside the brush and no math is needed. Otherwise |dx|,|dy| fit in
//     3 bits and their squares come from a tiny lookup (no multipliers).
//   - The work is split over LATENCY = 1 pipeline register. The parent must
//     therefore give us the column LATENCY pixels AHEAD of the one being
//     drawn (pattern_gen passes col - (80 - LATENCY)), so rgbc lines up.

module canvas #(
    parameter int LATENCY = 1            // clocks from colc/rowc to rgbc
) (
    input  logic       clk,
    /* verilator lint_off UNUSEDSIGNAL */
    input  logic [1:0] file,             // used again in step 2 (save file)
    input  logic [9:0] rowc,             // screen row inside the canvas (0..359); bit 0 unused (2x2 blocks)
    input  logic [9:0] colc,             // screen col inside the canvas, LATENCY px ahead; bit 0 unused
    /* verilator lint_on UNUSEDSIGNAL */
    input  logic [5:0] color,            // brush color (RRGGBB)
    input  logic [9:0] cursorX, cursorY, // brush center on the 240x180 grid
    input  logic [2:0] thiccness,        // brush radius - 1 (radius 1..8)
    output logic [5:0] rgbc
);

    localparam logic [5:0] WHITE = 6'b111111;

    // Grid position of this pixel (each grid cell is 2x2 screen pixels).
    logic [9:0] gx, gy;
    assign gx = {1'b0, colc[9:1]};
    assign gy = {1'b0, rowc[9:1]};

    // |a - b| for 10-bit values. Both differences are computed side by side
    // and one is picked, so the carry chains run in parallel, not in series.
    function automatic logic [9:0] absDiff(input logic [9:0] a, input logic [9:0] b);
        absDiff = (a >= b) ? a - b : b - a;
    endfunction

    // ---- Stage 1: distances, clamped to "near" (0..7) or "far" ----
    logic [9:0] adx, ady;
    assign adx = absDiff(cursorX, gx);
    assign ady = absDiff(cursorY, gy);

    logic [2:0] dxNear, dyNear;          // |dx|, |dy| when < 8
    logic       far;                     // |dx| >= 8 or |dy| >= 8: never in the brush
    always_ff @(posedge clk) begin
        dxNear <= adx[2:0];
        dyNear <= ady[2:0];
        far    <= (adx[9:3] != 7'd0) || (ady[9:3] != 7'd0);
    end

    // ---- Stage 2: dx^2 + dy^2 < radius^2 with small numbers only ----
    // Squares of 0..7 are at most 49 (6 bits); synthesis turns this into LUTs.
    function automatic logic [5:0] sq3(input logic [2:0] v);
        sq3 = 6'(v) * 6'(v);
    endfunction

    logic [6:0] dist2;                   // at most 49 + 49 = 98
    logic [6:0] radius2;                 // radius = thiccness + 1 -> 1..64
    assign dist2   = 7'(sq3(dxNear)) + 7'(sq3(dyNear));
    logic [6:0] radius;
    assign radius  = 7'(thiccness) + 7'd1;
    assign radius2 = 7'(radius * radius);

    logic inBrush;
    assign inBrush = !far && (dist2 < radius2);

    assign rgbc = inBrush ? color : WHITE;

endmodule
