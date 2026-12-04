module top (
    output logic [6:0] LED_left,
    output logic [6:0] LED_right,
    output logic [1:0] digit_enable
);

    logic clk;

    logic [29:0] count = 30'd0;

    logic [5:0] addr;
    logic [5:0] addr_next;

    logic [3:0] digit_left;
    logic [3:0] digit_right;

    // HSOSC component -> On chip oscillator
    SB_HFOSC # (
        .CLKHF_DIV("0b00")
    )   osc (
        .CLKHFPU(1'b1), // Power up
        .CLKHFEN(1'b1), // Enable
        .CLKHF(clk)
    );

    // Clock counter
    always_ff @(posedge clk) begin
        count <= count + 1'b1;
    end

    // Select ROM addresses
    assign addr = count[29:24];
    assign addr_next = addr + 6'd1;

    // Multiplex between the two display digits
    always_comb begin
        if (count[14] == 1'b0) begin
            digit_enable = 2'b01;
        end
        else begin
            digit_enable = 2'b10;
        end
    end

    // First digit
    rom rom_left (
        .addr(addr),
        .data(digit_left)
    );

    // Second digit
    rom rom_right (
        .addr(addr_next),
        .data(digit_right)
    );

    // Seven-segment displays
    sevenseg01 display_left (
        .ins(digit_left),
        .LED(LED_left)
    );

    sevenseg01 display_right (
        .ins(digit_right),
        .LED(LED_right)
    );

endmodule


module rom (
    input logic [5:0] addr,
    output logic [3:0] data
);

    always_comb begin
        case(addr)
            6'b000000: data = 4'd3;
            6'b000001: data = 4'd1;
            6'b000010: data = 4'd4;
            6'b000011: data = 4'd1;
            6'b000100: data = 4'd5;
            6'b000101: data = 4'd9;
            6'b000110: data = 4'd2;
            6'b000111: data = 4'd6;
            6'b001000: data = 4'd5;
            6'b001001: data = 4'd3;
            6'b001010: data = 4'd5;
            6'b001011: data = 4'd8;
            6'b001100: data = 4'd9;
            6'b001101: data = 4'd7;
            6'b001110: data = 4'd9;
            6'b001111: data = 4'd3;
            6'b010000: data = 4'd2;
            6'b010001: data = 4'd3;
            6'b010010: data = 4'd8;
            6'b010011: data = 4'd4;
            6'b010100: data = 4'd6;
            6'b010101: data = 4'd2;
            6'b010110: data = 4'd6;
            6'b010111: data = 4'd4;
            6'b011000: data = 4'd3;
            6'b011001: data = 4'd3;
            6'b011010: data = 4'd8;
            6'b011011: data = 4'd3;
            6'b011100: data = 4'd2;
            6'b011101: data = 4'd7;
            6'b011110: data = 4'd9;
            6'b011111: data = 4'd5;
            6'b100000: data = 4'd0;
            6'b100001: data = 4'd2;
            6'b100010: data = 4'd8;
            6'b100011: data = 4'd8;
            6'b100100: data = 4'd4;
            6'b100101: data = 4'd1;
            6'b100110: data = 4'd9;
            6'b100111: data = 4'd7;
            6'b101000: data = 4'd1;
            6'b101001: data = 4'd6;
            6'b101010: data = 4'd9;
            6'b101011: data = 4'd3;
            6'b101100: data = 4'd9;
            6'b101101: data = 4'd9;
            6'b101110: data = 4'd3;
            6'b101111: data = 4'd7;
            6'b110000: data = 4'd5;
            6'b110001: data = 4'd1;
            6'b110010: data = 4'd0;
            6'b110011: data = 4'd5;
            6'b110100: data = 4'd8;
            6'b110101: data = 4'd2;
            6'b110110: data = 4'd0;
            6'b110111: data = 4'd9;
            6'b111000: data = 4'd7;
            6'b111001: data = 4'd4;
            6'b111010: data = 4'd9;
            6'b111011: data = 4'd4;
            6'b111100: data = 4'd4;
            6'b111101: data = 4'd5;
            6'b111110: data = 4'd9;
            6'b111111: data = 4'd2;
            default: data = 4'd0;
        endcase
    end
endmodule

module sevenseg01 (
    input logic [3:0] ins,
    output logic [6:0] LED
);

    always_comb begin
        case(ins)
            4'b0000: LED = 7'b0000001;
            4'b0001: LED = 7'b1001111;
            4'b0010: LED = 7'b0010010;
            4'b0011: LED = 7'b0000110;
            4'b0100: LED = 7'b1001100;
            4'b0101: LED = 7'b0100100;
            4'b0110: LED = 7'b0100000;
            4'b0111: LED = 7'b0001111;
            4'b1000: LED = 7'b0000000;
            4'b1001: LED = 7'b0001100;
            4'b1010: LED = 7'b0001000;
            4'b1011: LED = 7'b1100000;
            4'b1100: LED = 7'b0110001;
            4'b1101: LED = 7'b1000010;
            4'b1110: LED = 7'b0110000;
            4'b1111: LED = 7'b0111000;
            default: LED = 7'b1111111;
        endcase
    end

endmodule
