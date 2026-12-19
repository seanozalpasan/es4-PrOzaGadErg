//---------------------------------------------
// File: saveFileIcon.sv   
// Author: Winslow
// Description: the bitmap for a save file icon that
//              is displayed on the left side of the
//              hud. There are 16 of them.
//---------------------------------------------

// SHIFT = log2(screen pixels per bitmap pixel): 2 -> 64 px icon, 1 -> 32 px.
module saveFileIcon #(
    parameter int SHIFT = 2
) (
    input  logic [5:0] row,
    input  logic [5:0] col,
    output logic pixel
);

    logic [15:0] bitmap [0:15];

    initial begin
        // Default: black
        for (int i = 0; i < 16; i++)
            bitmap[i] = 16'b0;

        bitmap[0]  = 16'b0110000011001100;
        bitmap[1]  = 16'b1110000011001110;
        bitmap[2]  = 16'b1110000011001111;
        bitmap[3]  = 16'b1110000011001111;
        bitmap[4]  = 16'b1110000000001111;
        bitmap[5]  = 16'b1111111111111111;
        bitmap[6]  = 16'b1111111111111111;
        bitmap[7]  = 16'b1111111111111111;
        bitmap[8]  = 16'b1100000000000011;
        bitmap[9]  = 16'b1100111111110011;
        bitmap[10] = 16'b1100000000000011;
        bitmap[11] = 16'b1100111111110011;
        bitmap[12] = 16'b1100000000000011;
        bitmap[13] = 16'b1100111111110011;
        bitmap[14] = 16'b1100000000000011;
        bitmap[15] = 16'b1111111111111111;
    end

    always_comb begin
        pixel = bitmap[4'(row >> SHIFT)][4'd15 - 4'(col >> SHIFT)];
    end

endmodule
