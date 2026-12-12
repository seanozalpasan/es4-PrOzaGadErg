module thicknessIcon (
    input  logic [7:0] row,
    input  logic [5:0] col,
    input  logic [2:0] thickness,
    output logic pixel
);

    logic [15:0] empty [0:15];
    logic [15:0] filled [0:15];

    initial begin
        for (int i = 0; i < 16; i++)
            empty[i] = 16'b0;

        empty[0]  = 16'b0000001111000000;
        empty[1]  = 16'b0000110000110000;
        empty[2]  = 16'b0001000000001000;
        empty[3]  = 16'b0010000000000100;
        empty[4]  = 16'b0100000000000010;
        empty[5]  = 16'b0100000000000010;
        empty[6]  = 16'b1000000000000001;
        empty[7]  = 16'b1000000000000001;
        empty[8]  = 16'b1000000000000001;
        empty[9]  = 16'b1000000000000001;
        empty[10] = 16'b0100000000000010;
        empty[11] = 16'b0100000000000010;
        empty[12] = 16'b0010000000000100;
        empty[13] = 16'b0001000000001000;
        empty[14] = 16'b0000110000110000;
        empty[15] = 16'b0000001111000000;

        for (int i = 0; i < 16; i++)
            filled[i] = 16'b0;

        filled[0]  = 16'b0000001111000000;
        filled[1]  = 16'b0000111111110000;
        filled[2]  = 16'b0001111111111000;
        filled[3]  = 16'b0011111111111100;
        filled[4]  = 16'b0111111111111110;
        filled[5]  = 16'b0111111111111110;
        filled[6]  = 16'b1111111111111111;
        filled[7]  = 16'b1111111111111111;
        filled[8]  = 16'b1111111111111111;
        filled[9]  = 16'b1111111111111111;
        filled[10] = 16'b0111111111111110;
        filled[11] = 16'b0111111111111110;
        filled[12] = 16'b0011111111111100;
        filled[13] = 16'b0001111111111000;
        filled[14] = 16'b0000111111110000;
        filled[15] = 16'b0000001111000000;
    end

    always_comb begin
        if (row < 8'd32 && thickness == 3'b111)
            pixel = filled[row >> 2][15 - (col >> 2)];
        else
            pixel = empty[row >> 2][15 - (col >> 2)];
    end

endmodule
