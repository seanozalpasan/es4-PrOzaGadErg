/*
//---------------------------------------------
// File:    
// Author:  
// Description: 
//---------------------------------------------
*/

// Decides which drawing is on screen, and when to save and load it.
//
// SD mode (card ready and the first load done): there are NUM_SLOTS drawings,
// DRAW01..DRAW16.BMP. Only one is in the FPGA at a time, in canvas file 0
// (the "working canvas"); the SD card is the real storage.
//   - nextBtn: save the current slot (if it changed), then load the next one
//     (16 wraps to 1).
//   - autosave: every AUTOSAVE_MS, if the drawing changed, save it.
//   - saveBtn: save now (if nothing else is running).
//   - The first time the card is ready, slot 1 is loaded.
// If the card fails in SD mode, drawing goes on, switching is ignored, and
// the drawing stays "changed": the autosave writes it once the card is back.
// A load that fails is retried when the card is back, so the canvas never
// keeps a half-loaded drawing under the wrong slot.
//
// Fallback mode (no card since power-up): the 3 on-chip canvases, cycled with
// nextBtn as before (no saving).
//
// "Changed" (dirty): the brush always paints under the cursor, so the drawing
// can only change when cursor, color or thickness change (`edit` pulse).
// After a load the drawing counts as unchanged. (The brush dot it paints
// where the cursor sits goes into the file only once you edit.)
// A file that isn't ours (loadBad) is skipped: the canvas keeps the previous
// drawing, unchanged, so it is never copied over the foreign file unless you
// draw on it.

module slot_manager #(
    parameter int CLK_HZ      = 25_175_000,
    parameter int AUTOSAVE_MS = 3000,
    parameter int NUM_SLOTS   = 16,
    parameter int NUM_FILES   = 3     // on-chip canvases (fallback mode)
) (
    input  logic       clk,
    input  logic       rst,

    input  logic       nextBtn,     // 1-clk pulse: next slot / canvas
    input  logic       saveBtn,     // 1-clk pulse: save now
    input  logic       edit,        // 1-clk pulse: the drawing may have changed
    input  logic       fsReady,     // card ready and files found
    input  logic       clearBusy,   // canvas_clearer uses the host port: wait

    // sd_saver / sd_loader
    output logic       saveStart,   // 1-clk pulses
    output logic       loadStart,
    input  logic       saveBusy,
    input  logic       saveDone,
    input  logic       saveFailed,
    input  logic       loadBusy,
    input  logic       loadDone,
    input  logic       loadBad,     // file not ours: skipped (canvas unchanged)
    input  logic       loadFailed,

    output logic [3:0] lookupSlot,  // slot table address (answer 1 clock later)
    output logic [3:0] slot,        // slot shown in the HUD (SD mode)
    output logic [1:0] file,        // canvas file on screen
    output logic       sdMode,
    output logic       busy         // a save or load runs (or waits for the card)
);

    localparam int AUTO_CLKS = CLK_HZ / 1000 * AUTOSAVE_MS;
    localparam int AW        = $clog2(AUTO_CLKS + 1);
    localparam logic [3:0] LAST_SLOT = 4'(NUM_SLOTS - 1);
    localparam logic [1:0] LAST_FILE = 2'(NUM_FILES - 1);

    typedef enum logic [2:0] {
        M_FALLBACK,     // no card yet: on-chip canvases
        M_IDLE,
        M_SAVE_SEL,     // lookupSlot settles (slot table read)
        M_SAVE_RUN,
        M_LOAD_WAIT,    // wait for the card, then look up the target slot
        M_LOAD_SEL,
        M_LOAD_RUN
    } state_t;

    state_t      state;
    logic [3:0]  target;        // slot being loaded
    logic        switchAfter;   // after this save, load `target`
    logic        dirty;
    logic        settle;
    logic [AW-1:0] autoCnt;
    logic [1:0]  fbFile;        // fallback canvas

    assign sdMode     = (state != M_FALLBACK);
    assign file       = sdMode ? 2'd0 : fbFile;
    assign busy       = sdMode && (state != M_IDLE);
    assign lookupSlot = (state == M_LOAD_WAIT || state == M_LOAD_SEL ||
                         state == M_LOAD_RUN) ? target : slot;

    always_ff @(posedge clk) begin
        if (rst) begin
            state       <= M_FALLBACK;
            slot        <= '0;
            target      <= '0;
            switchAfter <= 1'b0;
            dirty       <= 1'b0;
            settle      <= 1'b0;
            autoCnt     <= '0;
            fbFile      <= '0;
            saveStart   <= 1'b0;
            loadStart   <= 1'b0;
        end else begin
            saveStart <= 1'b0;
            loadStart <= 1'b0;
            if (edit) dirty <= 1'b1;

            // Autosave clock: one tick every AUTOSAVE_MS.
            if (autoCnt == AW'(AUTO_CLKS - 1)) autoCnt <= '0;
            else                               autoCnt <= autoCnt + 1'b1;

            case (state)
                M_FALLBACK: begin
                    if (nextBtn)
                        fbFile <= (fbFile == LAST_FILE) ? 2'd0 : fbFile + 2'd1;
                    if (fsReady) begin              // card arrived: load slot 1
                        target <= '0;
                        state  <= M_LOAD_WAIT;
                    end
                end

                M_IDLE:
                    if (fsReady) begin
                        if (nextBtn) begin
                            target      <= (slot == LAST_SLOT) ? 4'd0 : slot + 4'd1;
                            switchAfter <= 1'b1;
                            if (dirty) begin
                                settle <= 1'b0;
                                state  <= M_SAVE_SEL;
                            end else
                                state  <= M_LOAD_WAIT;
                        end else if (saveBtn || (dirty && autoCnt == '0)) begin
                            switchAfter <= 1'b0;
                            settle      <= 1'b0;
                            state       <= M_SAVE_SEL;
                        end
                    end

                M_SAVE_SEL: begin
                    settle <= 1'b1;
                    if (settle && !saveBusy && !loadBusy && !clearBusy) begin
                        saveStart <= 1'b1;
                        dirty     <= edit;          // changes from now on: next save
                        state     <= M_SAVE_RUN;
                    end
                end

                M_SAVE_RUN:
                    if (saveFailed) begin
                        dirty <= 1'b1;               // not saved: try again later
                        state <= M_IDLE;             // (no switch: the drawing stays)
                    end else if (saveDone) begin
                        if (switchAfter) state <= M_LOAD_WAIT;
                        else             state <= M_IDLE;
                    end

                M_LOAD_WAIT:
                    if (fsReady && !saveBusy && !loadBusy && !clearBusy) begin
                        settle <= 1'b0;
                        state  <= M_LOAD_SEL;
                    end

                M_LOAD_SEL: begin
                    settle <= 1'b1;
                    if (settle) begin
                        loadStart <= 1'b1;
                        state     <= M_LOAD_RUN;
                    end
                end

                default:                            // M_LOAD_RUN
                    if (loadFailed)
                        state <= M_LOAD_WAIT;       // retry when the card is back
                    else if (loadDone || loadBad) begin
                        slot  <= target;
                        dirty <= 1'b0;
                        state <= M_IDLE;
                    end
            endcase
        end
    end

endmodule
