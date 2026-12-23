/*
//---------------------------------------------
// File: hud.sv
// Author: Winslow
// Description: handles the logic for the display of the
//              64 selectable colors. Draws a white frame
//              around each color.
//---------------------------------------------
*/

// HUD color picker: 4 groups of 4x4 color boxes = all 64 colors (RRGGBB).
//
// Layout (rowh/colh are raw screen coordinates):
//   - The picker's top-left corner is at screen (HUD_X0, HUD_Y0).
//   - Each group is a 4x4 grid of CELL x CELL cells; groups are GROUP_PITCH apart.
//   - Inside each cell, the color box is (CELL - 2*MARGIN) square, with a
//     MARGIN on every side. The selected color gets a 1-px white frame on the
//     cell's outer edge, so the frame wraps around the box without covering it.
//
// Why no /, % or *: the original version computed the box with "% 24", "/ 24"
// and "grid_num * 100". On the iCE40 those turn into long carry chains, and the
// path from the pixel counters to the RGB pins took ~83 ns, more than two
// pixel periods (39.7 ns). The pins were still settling when the monitor
// sampled them, which drew the dark vertical lines through the boxes. Comparing
// against constants is only a few LUT levels deep.
//
// Color index = {group, box_row, box_col}: group picks the 16-color block and
// row/col pick the color inside it, so the index is a plain concatenation.
module hud #(
    parameter int HUD_X0      = 124,  // left edge of the picker (screen column)
    parameter int HUD_Y0      = 374,  // top edge of the picker (screen row)
    parameter int CELL        = 24,   // cell pitch (box + margins)
    parameter int MARGIN      = 2,    // gap between the frame and the box
    parameter int GROUP_PITCH = 100   // distance from one group to the next
) (
    input  logic       clk,
    input  logic [9:0] rowh,
    input  logic [9:0] colh,
    input  logic [5:0] color,   // currently selected color
    output logic [5:0] rgbh
);

    // In-cell offsets fit in 5 bits (requires CELL <= 32). Keeping them narrow
    // lets the box/frame checks use plain LUTs instead of 10-bit carry chains.
    localparam logic [4:0] LAST   = 5'(CELL - 1);        // frame position on the far edge
    localparam logic [4:0] BOX_LO = 5'(MARGIN);          // first box pixel in a cell
    localparam logic [4:0] BOX_HI = 5'(CELL - MARGIN);   // one past the last box pixel

    // Screen column where cell k of group g starts (k = 4 is the group's right
    // edge), and screen row where box row k starts (k = 4 is the bottom edge).
    function automatic logic [9:0] cell_x(int g, int k);
        cell_x = 10'(HUD_X0 + g * GROUP_PITCH + k * CELL);
    endfunction
    function automatic logic [9:0] cell_y(int k);
        cell_y = 10'(HUD_Y0 + k * CELL);
    endfunction

    // Timing: every comparison is colh/rowh against a constant, and all of them
    // run in parallel. Only one 5-bit subtraction follows. The serial version
    // (compare -> subtract -> compare -> subtract) was too slow for 25 MHz.
    //
    // Even so, compare -> pick group/cell -> origin -> subtract -> box test
    // came close to a whole 39.7 ns pixel clock, so it is split in 2 stages:
    //   stage 1: the comparisons and the group/cell choice, REGISTERED
    //   stage 2: offset inside the cell, box/frame tests, color
    // Stage 1 works one pixel AHEAD so its registered answer arrives exactly
    // with the pixel it is for: comparing "colh >= X - 1" now is the same as
    // "next column >= X". Rows only change at column 0, far left of the
    // picker, so the row comparisons are simply registered (same row).
    //
    // xg0..xg3[k] = "next column is at or past cell k of group 0..3"; yg[k] likewise for rows.
    logic [4:0] xg0, xg1, xg2, xg3, yg;
    for (genvar k = 0; k < 5; k++) begin : g_cmp
        assign xg0[k] = (colh >= cell_x(0, k) - 10'd1);
        assign xg1[k] = (colh >= cell_x(1, k) - 10'd1);
        assign xg2[k] = (colh >= cell_x(2, k) - 10'd1);
        assign xg3[k] = (colh >= cell_x(3, k) - 10'd1);
        assign yg[k]  = (rowh >= cell_y(k));
    end

    // ---------------- stage 1: which group / cell (for the next pixel) ----
    logic [1:0] group, box_col, box_row;
    logic [4:0] xg;              // the xg* compares for the group we are in
    logic       in_x, in_y;      // inside a group horizontally / inside the picker vertically

    always_comb begin
        // Groups start left to right, so the group is the last one we are past.
        if      (xg3[0]) begin group = 2'd3; xg = xg3; end
        else if (xg2[0]) begin group = 2'd2; xg = xg2; end
        else if (xg1[0]) begin group = 2'd1; xg = xg1; end
        else             begin group = 2'd0; xg = xg0; end

        // Same idea for the column inside that group, and for the row.
        if      (xg[3]) box_col = 2'd3;
        else if (xg[2]) box_col = 2'd2;
        else if (xg[1]) box_col = 2'd1;
        else            box_col = 2'd0;

        if      (yg[3]) box_row = 2'd3;
        else if (yg[2]) box_row = 2'd2;
        else if (yg[1]) box_row = 2'd1;
        else            box_row = 2'd0;

        in_x = xg[0] && !xg[4];      // not left of the picker, not in a gap or past it
        in_y = yg[0] && !yg[4];
    end

    logic [1:0] groupQ, box_colQ, box_rowQ;   // for the current pixel now
    logic       in_xQ, in_yQ;
    always_ff @(posedge clk) begin
        groupQ   <= group;
        box_colQ <= box_col;
        box_rowQ <= box_row;
        in_xQ    <= in_x;
        in_yQ    <= in_y;
    end

    // ---------------- stage 2: position in the cell, color ----------------
    logic [9:0] x_origin;        // screen column where the current cell starts
    logic [9:0] y_origin;        // screen row where the current cell starts
    logic [4:0] sx, sy;          // position inside the current cell (0..CELL-1)
    logic [5:0] index;
    logic       in_box, on_frame;

    always_comb begin
        // Where the current cell starts: a lookup among 16 constants (no multiply).
        x_origin = cell_x(0, 0);
        for (int i = 0; i < 16; i++)
            if ({groupQ, box_colQ} == 4'(i)) x_origin = cell_x(i / 4, i % 4);
        y_origin = cell_y(0);
        for (int i = 0; i < 4; i++)
            if (box_rowQ == 2'(i)) y_origin = cell_y(i);

        // Offset inside the cell. It is always 0..CELL-1, so only the low 5 bits matter.
        sx = colh[4:0] - x_origin[4:0];
        sy = rowh[4:0] - y_origin[4:0];

        index    = {groupQ, box_rowQ, box_colQ};
        in_box   = (sx >= BOX_LO) && (sx < BOX_HI) && (sy >= BOX_LO) && (sy < BOX_HI);
        on_frame = (sx == 5'd0) || (sx == LAST) || (sy == 5'd0) || (sy == LAST);

        rgbh = 6'b000000;   // black between boxes and outside the picker
        if (in_xQ && in_yQ) begin
            if (in_box)
                rgbh = index;                       // the color box itself, full size
            else if (on_frame && index == color)
                rgbh = 6'b111111;                   // white frame around the selected box
        end
    end

endmodule
