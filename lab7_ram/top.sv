module top (
    input logic record,
    input logic zero,
    input logic one,
    output logic led0,
    output logic led1
    );

    assign w_enable = ~record;
    assign btn0 = ~zero;
    assign btn1 = ~one;

    localparam WORD_SIZE = 2;
    localparam N_WORDS  = 256;
    localparam ADDR_WIDTH = 8;

    logic clk;
    // HSOSC component -> On chip oscillator
    SB_HFOSC #(
        .CLKHF_DIV("0b00")
    ) osc (
        .CLKHFPU(1'b1), // Power up
        .CLKHFEN(1'b1), // Enable
        .CLKHF(clk) // Clock output
    );

    logic [25:0] counter;

    logic tick;
    assign tick = (counter == 26'd0);


    logic [ADDR_WIDTH-1:0] sample_cntr;

    always_ff @(posedge clk) begin
        counter <= counter + 1'b1;
        if (tick && w_enable)
            sample_cntr <= sample_cntr + 1'b1;
    end

    // RAM connections
    logic [WORD_SIZE-1:0] read_data, write_data;
    logic write_en;

    assign write_data = {btn1, btn0};
    assign write_en   = w_enable && tick;

    ramdp #(
        .WORD_SIZE  (WORD_SIZE),
        .N_WORDS    (N_WORDS),
        .ADDR_WIDTH (ADDR_WIDTH)
    ) my_mem (
        .clk      (clk),
        .r_addr   (sample_cntr),
        .r_data   (read_data),
        .w_addr   (sample_cntr),
        .w_data   (write_data),
        .w_enable (write_en)
    );

    assign led0 = w_enable && btn0;
    assign led1 = w_enable && btn1;

    //need to figure out how to read the memory i just wrote

    //not sure if the code below works, need help playing what i wrote to memory
    //back after i release the button
    
    // always_ff @(posedge clk) begin
    //     counter <= counter + 1'b1;
    //     if (~w_enable)
    //         sample_cntr <= sample_cntr + 1'b1;
    //         led0 <= sample_cntr[25];
    // end


endmodule