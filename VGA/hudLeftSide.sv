module hudLeftSide (
    input logic [9:0] rowl,
    input logic [9:0] coll,
    input logic [1:0] file,
    output logic [5:0] rgbl
);

    logic thing;
    saveFileIcon icon(.row(6'(rowl)), .col(6'(coll)), .pixel(thing));

always_comb begin
    // if (((rowl > 10'd319 & rowl < 10'd384)||
    //      (rowl > 10'd191 & rowl < 10'd256)||
    //      (rowl > 10'd63 & rowl < 10'd128)) &&
    //      (coll < 10'd64)) begin

    //     if (thing)
    //         rgbl = 6'b111111;
    //     else
    //         rgbl = 6'b000000;
    // end else begin
    //         rgbl = 6'b000000;
    // end

    if((rowl > 10'd319 & rowl < 10'd384)&&
         (coll < 10'd64)) begin
        if (thing) begin
            if(file == 2'b10)
                rgbl = 6'(rowl+coll);
            else
                rgbl = 6'b111111;
        end else
            rgbl = 6'b000000;

    end
    else if((rowl > 10'd191 & rowl < 10'd256)&&
         (coll < 10'd64)) begin
        if (thing) begin
            if(file == 2'b01)
                rgbl = 6'(rowl+coll);
            else
                rgbl = 6'b111111;
        end else
            rgbl = 6'b000000;
    end
    else if((rowl > 10'd63 & rowl < 10'd128)&&
         (coll < 10'd64)) begin
        if (thing) begin
            if(file == 2'b00)
                rgbl = 6'(rowl+coll);
            else
                rgbl = 6'b111111;
        end else
            rgbl = 6'b000000;
    end else
        rgbl = 6'd0;
end

endmodule
