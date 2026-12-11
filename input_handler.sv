module input_handler (
    input logic [3:0] cw,
    input logic [3:0] ccw,
    input logic [3:0] press,
    input logic frame,
    output logic [3:0] buttons,
    output logic [6:0] rot1, rot2, rot3, rot4
);

    logic [3:0] buttons_;
    logic [6:0] rot1_, rot2_, rot3_, rot4_;

    always_ff @(posedge frame) begin
        buttons <= buttons_;
        rot1 <= rot1_;
        rot2 <= rot2_;
        rot3 <= rot3_;
        rot4 <= rot4_;
        buttons_ <= 4'b0;
        rot1_ <= 7'b0;
        rot2_ <= 7'b0;
        rot3_ <= 7'b0;
        rot4_ <= 7'b0;
    end

    always_ff @(posedge cw[0]) begin
        rot1_ <= rot1_ + 1'b1;
    end
    always_ff @(posedge ccw[0]) begin
        rot1_ <= rot1_ - 1'b1;
    end
    always_ff @(posedge press[0]) begin
        buttons[0] = 1'b1;
    end

    always_ff @(posedge cw[1]) begin
        rot2_ <= rot2_ + 1'b1;
    end
    always_ff @(posedge ccw[1]) begin
        rot2_ <= rot2_ - 1'b1;
    end
    always_ff @(posedge press[1]) begin
        buttons[1] = 1'b1;
    end

    always_ff @(posedge cw[2]) begin
        rot3_ <= rot3_ + 1'b1;
    end
    always_ff @(posedge ccw[2]) begin
        rot3_ <= rot3_ - 1'b1;
    end
    always_ff @(posedge press[2]) begin
        buttons[2] = 1'b1;
    end

    always_ff @(posedge cw[3]) begin
        rot4_ <= rot4_ + 1'b1;
    end
    always_ff @(posedge ccw[3]) begin
        rot4_ <= rot4_ - 1'b1;
    end
    always_ff @(posedge press[3]) begin
        buttons[3] = 1'b1;
    end

endmodule