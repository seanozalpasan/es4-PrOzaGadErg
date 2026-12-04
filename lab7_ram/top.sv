module top (
    input  logic record,
    input  logic zero,
    input  logic one,
    output logic led0,
    output logic led1
);
    localparam WORD_SIZE  = 2;
    localparam N_WORDS    = 256;
    localparam ADDR_WIDTH = 8;

    logic clk;
    SB_HFOSC #(.CLKHF_DIV("0b00")) osc (
        .CLKHFPU(1'b1),
        .CLKHFEN(1'b1),
        .CLKHF(clk)
    );

    // Buttons are active low, so invert them
    logic btn0, btn1;
    assign btn0 = ~zero;
    assign btn1 = ~one;

    // Synchronize the record button and remember its last value
    logic rec_meta, w_enable, w_prev;
    always_ff @(posedge clk) begin
        rec_meta <= ~record;
        w_enable <= rec_meta;
        w_prev   <= w_enable;   // value on the previous clock
    end

    logic pressed, released;
    assign pressed  =  w_enable && !w_prev;
    assign released = !w_enable &&  w_prev;

    // Sample timing and address
    logic [19:0] counter;
    logic [ADDR_WIDTH-1:0] sample_cntr;
    logic tick;
    assign tick = (counter == '1);   // true at the END of each sample period

    always_ff @(posedge clk) begin
        if (pressed || released) begin   // L6: restart from the beginning
            counter     <= '0;
            sample_cntr <= '0;
        end else begin
            counter <= counter + 1'b1;
            if (tick)
                sample_cntr <= sample_cntr + 1'b1;   // record AND playback
        end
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

    // Record: show buttons. Playback: show memory.
    assign led0 = w_enable ? btn0 : read_data[0];
    assign led1 = w_enable ? btn1 : read_data[1];
endmodule