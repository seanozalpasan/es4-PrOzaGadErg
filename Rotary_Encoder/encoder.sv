module rotary_encoder (
    input logic clk,
    input logic reset,
    input logic pinA,
    input logic pinB,

    output logic [7:0] encoderPosCount,
    output logic clockwise, counterclockwise
);

    logic pinALast;
    logic cleanA, cleanB;

    debounce debounceA (
        .clk(clk),
        .reset(reset),
        .noisy(pinA),
        .clean(cleanA)
    );

    debounce debounceB (
        .clk(clk),
        .reset(reset),
        .noisy(pinB),
        .clean(cleanB)
    );

    always_ff @(posedge clk) begin
        if (reset) begin
            pinALast <= 0;
            encoderPosCount <= 0;
            clockwise <= 0;
            counterclockwise <= 0;
        end
        else begin
            clockwise <= 0;
            counterclockwise <= 0;

            if (cleanA != pinALast) begin
                if (cleanB != cleanA) begin
                    encoderPosCount <= encoderPosCount + 1;
                    clockwise <= 1;
                end
                else begin
                    encoderPosCount <= encoderPosCount - 1;
                    counterclockwise <= 0;
                end
            end

            pinALast <= cleanA;
        end
    end

endmodule


module debounce #(
    parameter integer COUNT_MAX = 250000
)(
    input logic clk,
    input logic reset,
    input logic noisy,
    output logic clean
);

    localparam integer WIDTH = $clog2(COUNT_MAX);

    logic [WIDTH-1:0] count;

    // Synchronize the asynchronous input
    logic sync1, sync2;

    always_ff @(posedge clk) begin
        if (reset) begin
            sync1 <= 0;
            sync2 <= 0;
        end
        else begin
            sync1 <= noisy;
            sync2 <= sync1;
        end
    end

    // Debounce the synchronized input
    always_ff @(posedge clk) begin
        if (reset) begin
            clean <= 0;
            count <= 0;
        end
        else if (sync2 == clean) begin
            count <= 0;
        end
        else if (count == COUNT_MAX - 1) begin
            clean <= sync2;
            count <= 0;
        end
        else begin
            count <= count + 1;
        end
    end
endmodule