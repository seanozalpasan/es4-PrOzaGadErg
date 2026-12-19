//---------------------------------------------
// File: thicknessIcon.sv
// Author: Winslow
// Description: creates the thickness bar on the right hand side
//              of the HUD and dynamically changes in response
//              to how thick the brush is which is controlled through
//              a rotary encoder.
//---------------------------------------------

module thicknessIcon (
    input  logic [7:0] row,
    input  logic [5:0] col,
    input  logic [2:0] thickness,
    output logic [1:0] pixel
);

    logic [15:0] empty [0:15];
    logic [15:0] filled [0:15];

    //Bitmap of thickness meter. This was originally made because
    //the meter was going to be a more complex shape, but we liked
    //the simple rectangle and were too lazy to optimize it.
    initial begin
        for (int i = 0; i < 16; i++)
            empty[i] = 16'b0;

        empty[0]  = 16'b1111111111111111;
        empty[1]  = 16'b1100000000000011;
        empty[2]  = 16'b1100000000000011;
        empty[3]  = 16'b1100000000000011;
        empty[4]  = 16'b1100000000000011;
        empty[5]  = 16'b1100000000000011;
        empty[6]  = 16'b1100000000000011;
        empty[7]  = 16'b1100000000000011;
        empty[8]  = 16'b1100000000000011;
        empty[9]  = 16'b1100000000000011;
        empty[10] = 16'b1100000000000011;
        empty[11] = 16'b1100000000000011;
        empty[12] = 16'b1100000000000011;
        empty[13] = 16'b1100000000000011;
        empty[14] = 16'b1100000000000011;
        empty[15] = 16'b1111111111111111;

        for (int i = 0; i < 16; i++)
            filled[i] = 16'b0;

        filled[0]  = 16'b1111111111111111;
        filled[1]  = 16'b1111111111111111;
        filled[2]  = 16'b1111111111111111;
        filled[3]  = 16'b1111111111111111;
        filled[4]  = 16'b1111111111111111;
        filled[5]  = 16'b1111111111111111;
        filled[6]  = 16'b1111111111111111;
        filled[7]  = 16'b1111111111111111;
        filled[8]  = 16'b1111111111111111;
        filled[9]  = 16'b1111111111111111;
        filled[10] = 16'b1111111111111111;
        filled[11] = 16'b1111111111111111;
        filled[12] = 16'b1111111111111111;
        filled[13] = 16'b1111111111111111;
        filled[14] = 16'b1111111111111111;
        filled[15] = 16'b1111111111111111;
    end

    logic [3:0] bitmap_row;
    logic [3:0] bitmap_col;
    logic [4:0] fill_start;

    always_comb begin
        //scale screen to bitmap
        bitmap_row = row[7:4];  //divide row by 16
        bitmap_col = col[5:2];  //divide col by 4

        //calculate where the fill begins
        fill_start = 16 - ((thickness * 2) + 2);

        //draw pixel
        if (bitmap_row >= fill_start)
            pixel[1] = filled[bitmap_row][15 - bitmap_col];
        else
            pixel[1] = empty[bitmap_row][15 - bitmap_col];

        //check for borders for coloring inside
        pixel[0] = (bitmap_row != 4'd0) && (bitmap_row != 4'd15);
    end

endmodule
