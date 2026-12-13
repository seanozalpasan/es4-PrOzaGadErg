// Self-checking testbench for spi_master.
//
// MISO comes from one of two sources (chosen by `loopback`):
//   loopback = 1: MISO is wired straight to MOSI, so every byte must come back unchanged.
//   loopback = 0: a mode-0 SPI slave model, like the SD card. It samples MOSI on
//                 SCK rising edges and changes MISO 15 ns after each falling
//                 edge (an output delay, like a real card plus the adapter's buffer).
//                 It sends a byte different from the master's, so both
//                 directions are checked independently.
`timescale 1ns/1ps

module spi_master_tb;

    localparam int DIV_WIDTH = 6;

    logic clk = 0;
    logic rst = 1;
    logic [DIV_WIDTH-1:0] halfPeriod = 6'd2;
    logic start = 0;
    logic [7:0] txByte = 8'h00;
    logic [7:0] rxByte;
    logic busy, done, sck, mosi, miso;
    int   errors = 0;

    spi_master #(.DIV_WIDTH(DIV_WIDTH)) dut (
        .clk(clk), .rst(rst), .halfPeriod(halfPeriod), .start(start),
        .txByte(txByte), .rxByte(rxByte), .busy(busy), .done(done),
        .sck(sck), .mosi(mosi), .miso(miso));

    always #20 clk = ~clk;   // 25 MHz, close to pixclk

    // ---------------- MISO source ----------------
    logic       loopback = 1;
    logic [7:0] slaveShift = 8'hFF;  // slave's outgoing byte, MSB on MISO
    logic [7:0] slaveRx = 8'h00;     // what the slave sampled from MOSI
    assign miso = loopback ? mosi : slaveShift[7];

    always @(posedge sck) slaveRx = {slaveRx[6:0], mosi};
    always @(negedge sck) #15 slaveShift = {slaveShift[6:0], 1'b1};

    // ---------------- monitors ----------------
    // done pulses: count them, and check each lasts exactly one clock.
    int doneCount = 0;
    logic donePrev = 0;
    int longDone = 0;
    always @(posedge clk) begin
        if (done) doneCount++;
        if (done && donePrev) longDone++;
        donePrev = done;
    end

    // Mode 0 rule: MOSI may change only while SCK is low (or as SCK falls).
    // If SCK was high before AND after a clock edge, MOSI must not have changed.
    logic sckPrev = 0, mosiPrev = 1;
    int mosiViolations = 0;
    always @(posedge clk) begin
        #1;
        if (sckPrev && sck && (mosi !== mosiPrev)) mosiViolations++;
        sckPrev = sck;
        mosiPrev = mosi;
    end

    // SCK period: clocks between rising edges within one byte.
    int clkCount = 0;
    int lastRise = -1;
    int badPeriods = 0;
    always @(posedge clk) clkCount++;
    always @(posedge sck) begin
        if (lastRise >= 0 && (clkCount - lastRise) != 2 * int'(halfPeriod))
            badPeriods++;
        lastRise = clkCount;
    end

    // ---------------- helpers ----------------
    task automatic check(input string name, input logic ok);
        if (ok) $display("PASS: %s", name);
        else begin
            $display("FAIL: %s", name);
            errors++;
        end
    endtask

    // Start one byte and wait for done (with a timeout). Returns rxByte.
    task automatic xfer(input logic [7:0] tx, output logic [7:0] rx);
        int t;
        @(negedge clk);
        txByte = tx;
        start = 1;
        @(negedge clk);
        start = 0;
        t = 0;
        while (!done && t < 10_000) begin
            @(posedge clk); #1;
            t++;
        end
        if (t >= 10_000) begin
            $display("FAIL: timeout waiting for done (tx %h)", tx);
            errors++;
        end
        rx = rxByte;
        // One more clock before returning: lets the done counter (which counts
        // on the edge after the pulse) and the slave model's delayed MISO
        // shift after the last SCK fall finish before the next test step.
        @(posedge clk); #1;
        lastRise = -1;           // the next byte starts a new period count
    endtask

    // Loopback: rx must equal tx.
    task automatic loopTest(input logic [7:0] tx);
        logic [7:0] rx;
        xfer(tx, rx);
        check($sformatf("loopback half=%0d: sent %h got %h", halfPeriod, tx, rx), rx == tx);
    endtask

    // Slave: the master must receive slaveByte, the slave must receive tx.
    task automatic slaveTest(input logic [7:0] tx, input logic [7:0] slaveByte);
        logic [7:0] rx;
        slaveShift = slaveByte;
        xfer(tx, rx);
        check($sformatf("slave half=%0d: master got %h (want %h), slave got %h (want %h)",
                        halfPeriod, rx, slaveByte, slaveRx, tx),
              rx == slaveByte && slaveRx == tx);
    endtask

    // ---------------- tests ----------------
    initial begin
        logic [7:0] rx;
        int doneAtStart;

        $dumpvars(0, spi_master_tb);
        repeat (4) @(posedge clk);
        rst = 0;
        repeat (4) @(posedge clk); #1;
        check("idle after rst: SCK low, MOSI high, not busy, no done",
              sck == 0 && mosi == 1 && busy == 0 && done == 0);

        // 1. Loopback at the fast speed (halfPeriod 2 = 6.3 MHz at pixclk).
        loopback = 1;
        halfPeriod = 6'd2;
        loopTest(8'h00); loopTest(8'hFF); loopTest(8'hA5);
        loopTest(8'h5A); loopTest(8'h81); loopTest(8'h3C);

        // 2. Independent directions via the slave model, fast, odd and slow speeds.
        loopback = 0;
        halfPeriod = 6'd2;
        slaveTest(8'h40, 8'h01);   // like CMD0 going out, R1 = 0x01 coming back
        slaveTest(8'hFF, 8'hFE);   // like polling for the data token 0xFE
        slaveTest(8'h95, 8'h6A);
        halfPeriod = 6'd3;
        slaveTest(8'hC3, 8'h18);
        halfPeriod = 6'd32;        // init speed: 393 kHz
        slaveTest(8'h48, 8'hAA);
        slaveTest(8'h00, 8'h55);

        check("SCK period = 2 * halfPeriod clocks on every bit", badPeriods == 0);
        check("MOSI never changes while SCK is high (mode 0)", mosiViolations == 0);
        check("every done pulse is exactly 1 clock long", longDone == 0);
        check("12 bytes -> 12 done pulses", doneCount == 12);
        #1;
        check("idle between bytes: SCK low, MOSI high", sck == 0 && mosi == 1);

        // 3. start while busy is ignored: only one byte, unchanged.
        halfPeriod = 6'd2;
        loopback = 1;
        doneAtStart = doneCount;
        @(negedge clk); txByte = 8'h96; start = 1;
        @(negedge clk); start = 0;
        repeat (5) @(negedge clk);
        txByte = 8'h11; start = 1;        // mid-byte: must be ignored
        @(negedge clk); start = 0;
        while (!done) begin @(posedge clk); #1; end
        check("start while busy ignored: rx is the first byte", rxByte == 8'h96);
        repeat (60) @(posedge clk); #1;
        check("start while busy ignored: exactly one done", doneCount == doneAtStart + 1 && !busy);

        // 4. Back-to-back: start again right after done, no gap needed.
        doneAtStart = doneCount;
        xfer(8'h12, rx); xfer(8'h34, rx);
        check("back-to-back bytes: 2 done pulses, last rx correct",
              doneCount == doneAtStart + 2 && rx == 8'h34);

        // 5. rst in the middle of a byte returns to idle, with no done.
        halfPeriod = 6'd32;
        doneAtStart = doneCount;
        @(negedge clk); txByte = 8'h00; start = 1;
        @(negedge clk); start = 0;
        repeat (100) @(negedge clk);      // somewhere inside the byte
        rst = 1;
        @(negedge clk); rst = 0;
        #1;
        check("rst mid-byte: SCK low, MOSI high, not busy",
              sck == 0 && mosi == 1 && busy == 0);
        repeat (600) @(posedge clk);
        check("rst mid-byte: no done pulse afterwards", doneCount == doneAtStart);

        // 6. Works normally again after that rst.
        halfPeriod = 6'd2;
        loopTest(8'hE7);

        if (errors == 0) $display("ALL TESTS PASSED");
        else             $display("%0d TEST(S) FAILED", errors);
        $finish;
    end

endmodule
