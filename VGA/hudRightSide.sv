/*
//---------------------------------------------
// File: hudRightSide.sv
// Author: Winslow
// Description: uses the thickness icon to display the
//              current brush thickness on the right hand side
//              of the HUD.
//---------------------------------------------
*/

module hudRightSide (
    input logic [9:0] rowr,
    input logic [9:0] colr,
    input logic [5:0] fillcol,
    input logic [2:0] thiccness,
    output logic [5:0] rgbr
);

    logic [1:0] thing;
    thicknessIcon icon(.row(8'(rowr) - 8'd96), .col(6'(colr)), .thickness(thiccness), .pixel(thing));

always_comb begin
    //set the border to white and the inside filled portion to the color in use
    if (thing[1] && colr > 10'd575 && (rowr > 10'd95 && rowr < 10'd352))
        rgbr = (~thing[0] || ~((colr > 10'd583) && (colr < 10'd632))) ? 6'b111111 : fillcol;

    //set inside empty color to gray if using black
    else if (colr > 10'd575 && (rowr > 10'd95 && rowr < 10'd352))
        rgbr = (fillcol == 6'd0) ? 6'b101010 : 6'd0;

    //set inside empty color to black
    else
        rgbr = 6'd0;
end

endmodule
