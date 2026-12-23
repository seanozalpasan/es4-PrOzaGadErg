/*
//---------------------------------------------
// File: bmp_header.sv
// Author: Sean and Claude
// Description: This serves as a lookup table that saves the data
//              associated with each of the save files. It saves the
//              first 310 bytes of a save file. 14 are for the file
//              header, 40 are for the image header, and 256 are
//              for the color palette. This is used by sd_saver
//              and sd_loader.
//---------------------------------------------
*/

// The constant header of our save files: an 8-bit indexed BMP, WIDTH x HEIGHT,
// with a 64-color palette. Same bytes as tools/sd_prepare.py writes.
//
//   bytes   0..13   BITMAPFILEHEADER: "BM", file size, pixel data offset
//   bytes  14..53   BITMAPINFOHEADER: size, width, height (+ = bottom-up rows),
//                   1 plane, 8 bits/pixel, no compression, image size,
//                   72 dpi, 64 colors used
//   bytes  54..309  palette: 64 entries of {Blue, Green, Red, 0}.
//                   Entry i is the 6-bit color i = RRGGBB, so each pixel byte
//                   in the file is simply the color shown on screen.
//
// The palette is computed, not stored: a 2-bit channel value v maps to
// v * 85 = 0, 85, 170, 255, and v * 85 is just v repeated 4 times
// (85 = 0b01010101), so each palette byte is a few wires.
// Combinational: data follows offset in the same clock.

module bmp_header #(
    parameter int WIDTH  = 240,   // must be a multiple of 4 (no row padding)
    parameter int HEIGHT = 180
) (
    input  logic [8:0] offset,    // 0 .. HEADER_BYTES-1
    output logic [7:0] data
);

    localparam int NUM_COLORS   = 64;
    localparam int HEADER_BYTES = 14 + 40 + NUM_COLORS * 4;        // 310
    localparam int PIXEL_BYTES  = WIDTH * HEIGHT;                  // 43,200
    localparam int FILE_BYTES   = HEADER_BYTES + PIXEL_BYTES;      // 43,510
    localparam int DPM          = 2835;                            // 72 dpi in pixels/metre

    localparam logic [31:0] FILE_SIZE  = 32'(FILE_BYTES);
    localparam logic [31:0] PIX_OFFSET = 32'(HEADER_BYTES);
    localparam logic [31:0] W          = 32'(WIDTH);
    localparam logic [31:0] H          = 32'(HEIGHT);
    localparam logic [31:0] IMG_SIZE   = 32'(PIXEL_BYTES);
    localparam logic [31:0] RES        = 32'(DPM);
    localparam logic [31:0] COLORS     = 32'(NUM_COLORS);

    // Palette: entry = (offset - 54) / 4, component = (offset - 54) % 4.
    // (offset - 54 is at most 255 inside the palette, so 8 bits are enough.)
    logic [7:0] palOff;
    logic [5:0] entry;        // = the color RRGGBB
    assign palOff = 8'(offset - 9'd54);
    assign entry  = palOff[7:2];

    always_comb begin
        data = 8'h00;
        if (offset >= 9'd54) begin
            case (palOff[1:0])
                2'd0:    data = {4{entry[1:0]}};   // blue
                2'd1:    data = {4{entry[3:2]}};   // green
                2'd2:    data = {4{entry[5:4]}};   // red
                default: data = 8'h00;             // reserved
            endcase
        end else begin
            // Multi-byte numbers are little-endian (lowest byte first).
            case (offset)
                9'd0:  data = "B";
                9'd1:  data = "M";
                9'd2:  data = FILE_SIZE[7:0];
                9'd3:  data = FILE_SIZE[15:8];
                9'd4:  data = FILE_SIZE[23:16];
                9'd5:  data = FILE_SIZE[31:24];
                9'd10: data = PIX_OFFSET[7:0];
                9'd11: data = PIX_OFFSET[15:8];
                9'd14: data = 8'd40;                // info header size
                9'd18: data = W[7:0];
                9'd19: data = W[15:8];
                9'd22: data = H[7:0];               // positive: bottom-up
                9'd23: data = H[15:8];
                9'd26: data = 8'd1;                 // planes
                9'd28: data = 8'd8;                 // bits per pixel
                9'd34: data = IMG_SIZE[7:0];
                9'd35: data = IMG_SIZE[15:8];
                9'd36: data = IMG_SIZE[23:16];
                9'd38: data = RES[7:0];             // x pixels per metre
                9'd39: data = RES[15:8];
                9'd42: data = RES[7:0];             // y pixels per metre
                9'd43: data = RES[15:8];
                9'd46: data = COLORS[7:0];          // colors used
                default: data = 8'h00;              // reserved fields, high bytes
            endcase
        end
    end

endmodule
