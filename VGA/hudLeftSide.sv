/*
//---------------------------------------------
// File: hudLeftSide.sv
// Author: Sean and Claude, Winslow
// Description: displays the onboard LED's color to show
//              the status of the SD card and also shows
//              the 16 save files. The current save file has
//              a rainbow pattern.
//---------------------------------------------
*/

// Left HUD column (screen columns 0..79): the save slots and the SD status.
//
//   rows  8..23   status bar: the onboard LED's color (blue = busy,
//                 green = ready, red blinks = error, dark = no card)
//   rows 36..459  16 save icons, 2 per row, 8 rows, each 32x32 px
//                 (the saveFileIcon bitmap at 2x). Slot numbers run left to
//                 right, top to bottom: row 1 = slots 1, 2; row 2 = 3, 4; ...
//
// The selected icon is drawn in rainbow colors, the others white. Without a
// card only the first `numShown` icons appear (the 3 on-chip canvases).
//
// Like hud.sv, every test compares row/col with a constant (no multiply, no
// divide), so this stays short enough for the 25 MHz pixel clock.
module hudLeftSide #(
    parameter int ICON   = 32,   // icon size (screen px); must be 32 (5-bit offsets)
    parameter int X_L    = 6,    // left column of icons starts here
    parameter int X_R    = 42,   // right column
    parameter int Y0     = 36,   // first icon row starts here
    parameter int PITCH  = 56,   // row-to-row distance (must be < 64)
    parameter int BAR_X0 = 6, parameter int BAR_X1 = 74,
    parameter int BAR_Y0 = 8, parameter int BAR_Y1 = 24
) (
    input  logic [9:0] rowl,
    input  logic [9:0] coll,
    input  logic [3:0] selected,     // highlighted slot (0 = slot 1)
    input  logic [4:0] numShown,     // how many icons to draw (16 or 3)
    input  logic [5:0] status,       // status bar color
    output logic [5:0] rgbl
);

    function automatic logic [9:0] rowStart(int k);
        rowStart = 10'(Y0 + k * PITCH);
    endfunction
    function automatic logic [5:0] rowStartLow(int k);   // its low 6 bits
        rowStartLow = 6'((Y0 + k * PITCH) % 64);
    endfunction

    // Which icon row we are in: the last one whose start we are past.
    logic [7:0] past;
    for (genvar k = 0; k < 8; k++) begin : g_rows
        assign past[k] = (rowl >= rowStart(k));
    end

    logic [2:0] iconRow;
    logic [5:0] yStart;          // low bits of the icon row's start (enough for dy)
    logic [5:0] dy;              // row - start of that icon row (0..PITCH-1 < 64)
    logic       inY, inL, inR;
    logic [4:0] sx, sy;
    logic [3:0] index;
    logic       pixel;

    saveFileIcon #(.SHIFT(1)) icon(.row({1'b0, sy}), .col({1'b0, sx}), .pixel(pixel));

    always_comb begin
        iconRow = 3'd0;
        yStart  = rowStartLow(0);
        for (int k = 1; k < 8; k++)
            if (past[k]) begin
                iconRow = 3'(k);
                yStart  = rowStartLow(k);
            end
    end

    // Position inside the icon (separate from the color logic below, which
    // needs the bitmap pixel that these select).
    assign dy  = rowl[5:0] - yStart;            // exact: the true difference is < 64
    assign inY = past[0] && (dy < 6'(ICON)) && (rowl < rowStart(8));
    assign sy  = dy[4:0];
    assign inL = (coll >= 10'(X_L)) && (coll < 10'(X_L + ICON));
    assign inR = (coll >= 10'(X_R)) && (coll < 10'(X_R + ICON));
    assign sx  = inR ? (coll[4:0] - 5'(X_R)) : (coll[4:0] - 5'(X_L));
    assign index = {iconRow, inR};

    always_comb begin
        rgbl = 6'd0;
        if (rowl >= 10'(BAR_Y0) && rowl < 10'(BAR_Y1) &&
            coll >= 10'(BAR_X0) && coll < 10'(BAR_X1))
            rgbl = status;
        else if (inY && (inL || inR) && pixel && ({1'b0, index} < numShown))
            rgbl = (index == selected) ? 6'(rowl + coll) : 6'b111111;
    end

endmodule
