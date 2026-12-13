module canvas (
    input logic clk,
    input logic [1:0] file,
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
//RAMRAMRAM

logic writeEnable;
logic [16:0] addr;

addrConvert converter(.row(rowc[9:1]), .col(colc[9:1]), .file(file), .addr(addr));

always_comb begin
    writeEnable = (distanceSquared < radius * radius) ? 1'b1 : 1'b0;
end

ramdp my_mem (
    .clk      (clk),
    .r_addr   (addr),
    .r_data   (rgbc),
    .w_addr   (addr + 4'b1111),
    .w_data   (color),
    .w_enable (writeEnable)
);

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
