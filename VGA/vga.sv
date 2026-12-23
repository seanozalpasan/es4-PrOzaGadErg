/*---------------------------------------------
// File: vga.sv
// Author: Winslow
// Description: this produces the position and signals
//              for a VGA monitor screen. The other modules
//              receive the row and col to know what pixel
//              is currently being drawn.
//---------------------------------------------
*/
module vga (
    input logic pixclk,
    output logic valid,
    output logic [9:0] row,
    output logic [9:0] col,
    output logic hsync,
    output logic vsync
);

//converts the pixel clock to row and col variables
always_ff @(posedge pixclk) begin
    if (col == 10'd799) begin
        col <= 10'd0;
        row = (row == 10'd524) ? 10'd0 : row + 10'd1;
    end else begin
        col <= col + 10'd1;
    end
end

//sets hsync and vsync for the vga
always_comb begin
	valid = (row < 10'd480) & (col < 10'd640);
	hsync = (col > 10'd655) & (col < 10'd752);
	vsync = (row > 10'd489) & (row < 10'd492);
end

endmodule
