module hud (
    input logic [9:0] rowh,
    input logic [9:0] colh,
    input logic [5:0] color,
    output logic [5:0] rgbh
);

    logic [5:0] pixel_index;
    logic [9:0] x_offset;
    logic [9:0] y_offset;

    logic [9:0] grid_x;
    logic [9:0] grid_y;

    logic [9:0] square_x;
    logic [9:0] square_y;

    logic [9:0] grid_num;

    always_comb begin

        // Default output is black
        rgbh = 6'b000000;

        // Default values
        pixel_index = 6'b000000;
        x_offset = 0;
        y_offset = 0;

        grid_x = 0;
        grid_y = 0;

        square_x = 0;
        square_y = 0;

        grid_num = 0;

        // Check if pixel is inside the HUD display area
        if ((rowh >= 10'd14 && rowh < 10'd106) &&
            (colh >= 10'd44 && colh < 10'd436)) begin

            // Calculate position relative to HUD
            x_offset = colh - 10'd44;
            y_offset = rowh - 10'd14;

            // Determine which horizontal grid the pixel belongs to
            if (x_offset < 10'd92)
                grid_num = 0;
            else if (x_offset >= 10'd100 && x_offset < 10'd192)
                grid_num = 1;
            else if (x_offset >= 10'd200 && x_offset < 10'd292)
                grid_num = 2;
            else if (x_offset >= 10'd300 && x_offset < 10'd392)
                grid_num = 3;

            // Calculate position within the selected grid
            grid_x = x_offset - (grid_num * 10'd100);
            grid_y = y_offset;

            // Determine position within a 20x20 square
            square_x = grid_x % 10'd24;
            square_y = grid_y % 10'd24;

            // Check if pixel belongs to one of the 4x4 color squares
            if ((grid_x < 10'd92) &&
                (grid_y < 10'd92) &&
                (square_x < 10'd20) &&
                (square_y < 10'd20)) begin

                // Calculate color index
                pixel_index = (grid_num * 6'd16) +
                              ((grid_y / 10'd24) * 6'd4) +
                              (grid_x / 10'd24);

                // Selected color has a white border
                if (pixel_index == color) begin

                    if ((square_x == 0) ||
                        (square_x == 19) ||
                        (square_y == 0) ||
                        (square_y == 19))
                        rgbh = 6'b111111;

                    else
                        rgbh = pixel_index;

                end

                // Other colors have black borders
                else begin

                    if ((square_x == 0) ||
                        (square_x == 19) ||
                        (square_y == 0) ||
                        (square_y == 19))
                        rgbh = 6'b000000;

                    else
                        rgbh = pixel_index;

                end

            end

        end

    end

endmodule
