module top(
    input logic data,
    output logic latOut, clkOut,
    output logic [7:0] butOut
);

    logic clk;
    logic [19:0] count;
    logic NESclk;
    logic [10:0] NEScount;

    logic latch, clock;
    logic [7:0] shiftreg;
    logic [7:0] buttons;

SB_HFOSC #(
    .CLKHF_DIV("0b00")
    ) osc (
    .CLKHFPU(1'b1), // Power up
    .CLKHFEN(1'b1), // Enable
    .CLKHF(clk) // Clock output
);

    always_ff @(posedge clk) begin
        count <= count + 1;
    end

    assign NESclk = count[8];
    assign NEScount = count[19:9];

    assign latch = (NEScount == 11'h7FF);
    assign clock = (NEScount[10:3] == 8'h00) & NESclk;

    assign latOut = latch;
    assign clkOut = NESclk;

    always_ff @(posedge clock) begin
        shiftreg[7] <= shiftreg[6];
        shiftreg[6] <= shiftreg[5];
        shiftreg[5] <= shiftreg[4];
        shiftreg[4] <= shiftreg[3];
        shiftreg[3] <= shiftreg[2];
        shiftreg[2] <= shiftreg[1];
        shiftreg[1] <= shiftreg[0];
        shiftreg[0] <= data;
    end

    always_ff @(posedge NESclk) begin
        if(NEScount == 11'd8) begin
            buttons <= shiftreg;
        end
    end

    assign butOut = buttons;

endmodule