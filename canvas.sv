module canvas (
    input logic [9:0] rowc,
    input logic [9:0] colc,
    input logic [5:0] color,
    input logic [9:0] cursorX, cursorY,
    input logic [2:0] thiccness,
    output logic [5:0] rgbc
);

logic signed [10:0] cursorXDiff, cursorYDiff;
logic [21:0] xSquared, ySquared;
logic [22:0] distanceSquared;
logic [5:0] radius;

assign cursorXDiff = $signed({1'b0, cursorX}) - $signed({1'b0, (colc / 2)});
assign cursorYDiff = $signed({1'b0, cursorY}) - $signed({1'b0, (rowc / 2)});

assign xSquared = cursorXDiff * cursorXDiff;
assign ySquared = cursorYDiff * cursorYDiff;
assign distanceSquared = xSquared + ySquared;

assign radius = thiccness + 1'b1;

always_comb begin
    rgbc = 6'b111111;

    if(distanceSquared < radius * radius) begin
        rgbc = color;
    end

end

// ramdp #(
//     .WORD_SIZE  (WORD_SIZE),
//     .N_WORDS    (N_WORDS),
//     .ADDR_WIDTH (ADDR_WIDTH)
// ) my_mem (
//     .clk      (clk),
//     .r_addr   (sample_cntr),
//     .r_data   (read_data),
//     .w_addr   (sample_cntr),
//     .w_data   (write_data),
//     .w_enable (write_en)
// );

// logic clk;
// SB_HFOSC #(.CLKHF_DIV("0b00")) osc (
//     .CLKHFPU(1'b1),
//     .CLKHFEN(1'b1),
//     .CLKHF(clk)
// );

// // Sample timing and address
// logic [19:0] counter;
// logic [ADDR_WIDTH-1:0] sample_cntr;
// logic tick;
// assign tick = (counter == '1);   // true at the END of each sample period

// always_ff @(posedge clk) begin
//     if (pressed || released) begin   // L6: restart from the beginning
//         counter     <= '0;
//         sample_cntr <= '0;
//     end else begin
//         counter <= counter + 1'b1;
//         if (tick)
//             sample_cntr <= sample_cntr + 1'b1;   // record AND playback
//     end
// end

// // RAM connections
// logic [WORD_SIZE-1:0] read_data, write_data;
// logic write_en;
// assign write_data = {btn1, btn0};
// assign write_en   = w_enable && tick;


endmodule