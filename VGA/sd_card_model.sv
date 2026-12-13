`ifndef SYNTHESIS
// TESTBENCH ONLY: behavioral microSD card in SPI mode.
// The whole file is skipped by synthesis (yosys defines SYNTHESIS), because it
// uses delays and other simulation-only constructs.
//
// What it does:
//   CMD0 (CRC 0x95 checked), CMD8 (CRC 0x87 checked, echoes the check pattern),
//   CMD55 + ACMD41 (busy for `acmd41BusyRounds` rounds, then ready),
//   CMD58 (OCR with power-up and CCS bits),
//   CMD17 single-block read: `readDelayBytes` x 0xFF, token 0xFE, 512 bytes, 2 CRC.
//   CMD24 single-block write: waits for token 0xFE, takes 512 bytes + 2 CRC,
//         answers 0x05 (accepted), then busy (0x00) for `writeBusyBytes` bytes.
//   Anything else -> "illegal command".
// Sectors: up to MAX_SECTORS sectors can hold data (setByte or CMD24);
// every other sector reads as all zeros.
// It answers each command after one 0xFF byte (NCR = 1), like a fast card.
//
// SPI mode 0, like a real card: samples MOSI on SCK rising edges and changes
// MISO 10 ns after falling edges. MISO is released (pulled up = 1) while CS is high.
//
// The testbench configures it by writing these variables directly
// (e.g. `card.present = 0;`) and reads the statistics at the bottom.
`timescale 1ns/1ps

module sd_card_model (
    input  logic cs,     // active low
    input  logic sck,
    input  logic mosi,
    output logic miso
);

    // ---------------- configuration (set by the testbench) ----------------
    bit present           = 1;   // 0 = slot empty: no response at all
    bit v1Card            = 0;   // 1 = old v1 card: CMD8 is an illegal command
    bit sdhc              = 1;   // CCS bit in the OCR (1 = SDHC, block addressing)
    int acmd41BusyRounds  = 3;   // ACMD41 answers "busy" this many times first
    int readDelayBytes    = 3;   // 0xFF bytes before the data token
    bit readErrorToken    = 0;   // 1 = CMD17 answers with error token 0x08
    bit readNoToken       = 0;   // 1 = CMD17 never sends a token (all 0xFF)
    int writeBusyBytes    = 20;  // bytes of 0x00 (busy) after accepting a block
    bit writeReject       = 0;   // 1 = data response "write error" (0x0D)
    bit writeStuckBusy    = 0;   // 1 = busy forever after a block

    // ---------------- statistics (read by the testbench) ----------------
    int  highClocksBeforeCmd0 = 0;   // SCK edges with CS high before the first CMD0
    real minInitPeriodNs      = 1.0e9; // shortest SCK period before ACMD41 finished
    int  cmdCount [0:63];            // how many times each command index arrived
    bit  hcsSeen              = 0;   // ACMD41 argument had the HCS bit (30) set
    logic [31:0] lastReadLba  = 0;   // argument of the last CMD17
    logic [31:0] lastWriteLba = 0;   // argument of the last CMD24
    int  blocksWritten        = 0;   // blocks accepted and stored
    int  crcErrors            = 0;   // CMD0/CMD8 frames with a wrong CRC

    // ---------------- card state ----------------
    bit       spiMode  = 0;    // CMD0 received with CS low
    bit       idle     = 1;    // in idle state (not finished power-up)
    bit       appCmd   = 0;    // previous command was CMD55
    bit       sawCmd0  = 0;
    int       busyLeft = 0;

    logic [7:0] rxShift = 8'h00;
    int         rxBits  = 0;          // bits received in the current byte
    logic [7:0] cmd [0:5];            // command frame being collected
    int         cmdIdx  = 0;          // 0 = waiting for a start byte (01xxxxxx)

    // CMD24 data phase: 0 = not writing, 1 = waiting for the 0xFE token,
    // 2 = receiving 512 data bytes, 3 = receiving the 2 CRC bytes.
    int          wrPhase = 0;
    int          wrCount = 0;
    logic [31:0] wrLba   = 0;
    logic [7:0]  wrBuf [0:511];

    localparam int QSIZE = 1024;
    logic [7:0] queue [0:QSIZE-1];    // response bytes waiting to go out
    int         qHead = 0, qTail = 0;
    logic [7:0] curOut = 8'hFF;       // byte being shifted out on MISO
    logic       misoOut = 1'b1;
    real        lastRise = -1.0;

    assign miso = (present && !cs) ? misoOut : 1'b1;   // 1 = pull-up

    initial for (int i = 0; i < 64; i++) cmdCount[i] = 0;

    // ---------------- sector storage ----------------
    // A small table: slot k holds sector sectorLba[k] (if sectorUsed[k]).
    localparam int MAX_SECTORS = 256;
    logic [31:0] sectorLba  [0:MAX_SECTORS-1];
    bit          sectorUsed [0:MAX_SECTORS-1];
    logic [7:0]  sectorData [0:MAX_SECTORS*512-1];
    initial for (int k = 0; k < MAX_SECTORS; k++) sectorUsed[k] = 0;

    // Slot holding `lba`, or -1.
    function automatic int findSector(input logic [31:0] lba);
        for (int k = 0; k < MAX_SECTORS; k++)
            if (sectorUsed[k] && sectorLba[k] == lba) return k;
        return -1;
    endfunction

    // Testbench API: set one byte of one sector (other bytes start as 0).
    task automatic setByte(input logic [31:0] lba, input int offset, input logic [7:0] value);
        int k;
        k = findSector(lba);
        if (k < 0) begin
            for (k = 0; k < MAX_SECTORS && sectorUsed[k]; k++) ;
            if (k == MAX_SECTORS) begin
                $display("sd_card_model: out of sector slots");
                $finish;
            end
            sectorUsed[k] = 1;
            sectorLba[k]  = lba;
            for (int i = 0; i < 512; i++) sectorData[k*512 + i] = 8'h00;
        end
        sectorData[k*512 + offset] = value;
    endtask

    function automatic logic [7:0] getByte(input logic [31:0] lba, input int offset);
        int k;
        k = findSector(lba);
        if (k < 0) return 8'h00;
        return sectorData[k*512 + offset];
    endfunction

    // Forget all sector contents.
    task automatic clearSectors();
        for (int k = 0; k < MAX_SECTORS; k++) sectorUsed[k] = 0;
    endtask

    // Forget everything, like removing and re-inserting the card.
    task automatic powerCycle();
        spiMode = 0; idle = 1; appCmd = 0; sawCmd0 = 0;
        busyLeft = acmd41BusyRounds;
        rxBits = 0; cmdIdx = 0; qHead = 0; qTail = 0; curOut = 8'hFF; misoOut = 1;
        highClocksBeforeCmd0 = 0; minInitPeriodNs = 1.0e9; lastRise = -1.0;
        hcsSeen = 0; crcErrors = 0; wrPhase = 0; blocksWritten = 0;
        for (int i = 0; i < 64; i++) cmdCount[i] = 0;
    endtask

    task automatic push(input logic [7:0] b);
        queue[qTail % QSIZE] = b;
        qTail++;
    endtask

    function automatic logic [7:0] pop();
        if (qHead == qTail) return 8'hFF;   // nothing to say: MISO stays high
        pop = queue[qHead % QSIZE];
        qHead++;
    endfunction

    function automatic logic [7:0] r1();
        return {7'd0, idle};
    endfunction

    // A full 6-byte command frame has arrived: answer it.
    task automatic execute();
        logic [5:0]  idx;
        logic [31:0] arg;
        logic [7:0]  crc;
        bit          wasApp;
        idx = cmd[0][5:0];
        arg = {cmd[1], cmd[2], cmd[3], cmd[4]};
        crc = cmd[5];
        cmdCount[idx]++;
        wasApp = appCmd;
        appCmd = 0;

        if (!spiMode && idx != 6'd0) return;   // not in SPI mode yet: ignore

        push(8'hFF);                            // NCR: one byte before R1
        case (idx)
            6'd0: begin
                if (crc != 8'h95) begin
                    crcErrors++;
                    qTail--;                    // wrong CRC: no answer at all
                end else begin
                    spiMode = 1; idle = 1; sawCmd0 = 1;
                    busyLeft = acmd41BusyRounds;
                    push(8'h01);
                end
            end
            6'd8: begin
                if (crc != 8'h87) begin
                    crcErrors++;
                    push(r1() | 8'h08);         // CRC error bit
                end else if (v1Card) begin
                    push(r1() | 8'h04);         // illegal command
                end else begin
                    push(r1());
                    push(8'h00); push(8'h00);
                    push({4'h0, arg[11:8]});    // voltage accepted
                    push(arg[7:0]);             // check pattern echo
                end
            end
            6'd55: begin
                push(r1());
                appCmd = 1;
            end
            6'd41: begin
                if (!wasApp) push(r1() | 8'h04);
                else begin
                    hcsSeen = arg[30];
                    if (busyLeft > 0) begin
                        busyLeft--;
                        push(8'h01);
                    end else begin
                        idle = 0;
                        push(8'h00);
                    end
                end
            end
            6'd58: begin
                push(r1());
                push({~idle, sdhc, 6'd0});      // OCR[31:24]: power-up done, CCS
                push(8'hFF); push(8'h80); push(8'h00);  // 2.7-3.6 V window
            end
            6'd17: begin
                lastReadLba = arg;
                if (idle) push(r1() | 8'h04);   // not initialized
                else begin
                    push(8'h00);                // R1: accepted
                    for (int i = 0; i < readDelayBytes; i++) push(8'hFF);
                    if (readErrorToken) push(8'h08);       // error token: out of range
                    else if (!readNoToken) begin
                        push(8'hFE);                       // data token
                        for (int i = 0; i < 512; i++) push(getByte(arg, i));
                        push(8'h12); push(8'h34);          // CRC (not checked)
                    end
                end
            end
            6'd24: begin
                lastWriteLba = arg;
                if (idle) push(r1() | 8'h04);   // not initialized
                else begin
                    push(8'h00);                // R1: accepted, now send the data
                    wrLba   = arg;
                    wrPhase = 1;
                end
            end
            default: push(r1() | 8'h04);        // illegal command
        endcase
    endtask

    // A byte of the CMD24 data phase arrived.
    task automatic writeByte(input logic [7:0] b);
        case (wrPhase)
            1: if (b == 8'hFE) begin wrPhase = 2; wrCount = 0; end   // 0xFF = gap
            2: begin
                wrBuf[wrCount] = b;
                wrCount++;
                if (wrCount == 512) begin wrPhase = 3; wrCount = 0; end
            end
            default: begin   // 3: CRC bytes (ignored)
                wrCount++;
                if (wrCount == 2) begin
                    wrPhase = 0;
                    if (writeReject) push(8'h0D);       // data response: write error
                    else begin
                        for (int i = 0; i < 512; i++) setByte(wrLba, i, wrBuf[i]);
                        blocksWritten++;
                        push(8'h05);                    // data response: accepted
                        for (int i = 0; i < (writeStuckBusy ? QSIZE - 8 : writeBusyBytes); i++)
                            push(8'h00);                // busy
                    end
                end
            end
        endcase
    endtask

    task automatic gotByte(input logic [7:0] b);
        if (wrPhase != 0) writeByte(b);
        else if (cmdIdx == 0) begin
            if (b[7:6] == 2'b01) begin          // start bit 0, transmission bit 1
                cmd[0] = b;
                cmdIdx = 1;
            end
        end else begin
            cmd[cmdIdx] = b;
            cmdIdx++;
            if (cmdIdx == 6) begin
                cmdIdx = 0;
                execute();
            end
        end
    endtask

    always @(posedge sck) begin
        if (present) begin
            if (idle && lastRise >= 0.0 && ($realtime - lastRise) < minInitPeriodNs)
                minInitPeriodNs = $realtime - lastRise;
            lastRise = $realtime;

            if (cs) begin
                if (!sawCmd0) highClocksBeforeCmd0++;
            end else begin
                rxShift = {rxShift[6:0], mosi};
                rxBits++;
                if (rxBits == 8) begin
                    rxBits = 0;
                    gotByte(rxShift);
                    curOut = pop();             // next byte to send
                end
            end
        end
    end

    // MISO changes shortly after each falling edge (output delay).
    always @(negedge sck) #10 misoOut = curOut[7 - rxBits];

    // Raising CS ends any transfer: the card drops its partial byte and replies.
    always @(posedge cs) begin
        rxBits = 0; cmdIdx = 0; qHead = 0; qTail = 0; wrPhase = 0;
        curOut = 8'hFF; misoOut = 1'b1;
    end

endmodule
`endif
