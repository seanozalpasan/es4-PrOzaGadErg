module hud (
    input logic valid,
    input logic [9:0] row,
    input logic [9:0] col,
    output logic [5:0] rgb
);
//constants

logic [9:0] HUD_TOP = 20;
logic [9:0] HUD_BOT = 100;


always_comb begin
    if (valid) begin
        rgb = {3'(row / 10'd60), 3'(col / 10'd80)};
    end else begin
        rgb = 6'd0;
    end
end

endmodule
