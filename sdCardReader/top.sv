module top (
    output logic led_r,   // pin 41
    output logic led_g,   // pin 39
    output logic led_b    // pin 40
);
    // Internal 48 MHz oscillator (no clock jumper needed)
    logic clk;
    SB_HFOSC #(.CLKHF_DIV("0b00")) hfosc (
        .CLKHFPU(1'b1), .CLKHFEN(1'b1), .CLKHF(clk)
    );

    localparam int HALF_PERIOD = 24_000_000;   // 0.5 s at 48 MHz
    logic [24:0] count = '0;
    logic        blink = 1'b0;

    always_ff @(posedge clk) begin
        if (count == HALF_PERIOD - 1) begin
            count <= '0;
            blink <= ~blink;
        end else
            count <= count + 1'b1;
    end

    // LED pins are the UP5K's dedicated RGB current-sink pins
    SB_RGBA_DRV #(
        .CURRENT_MODE("0b1"),
        .RGB0_CURRENT("0b000001"),
        .RGB1_CURRENT("0b000001"),
        .RGB2_CURRENT("0b000001")
    ) rgb_drv (
        .CURREN(1'b1), .RGBLEDEN(1'b1),
        .RGB0PWM(1'b0),    // green off
        .RGB1PWM(1'b0),    // blue off
        .RGB2PWM(blink),   // red blinks
        .RGB0(led_g), .RGB1(led_b), .RGB2(led_r)
    );
endmodule