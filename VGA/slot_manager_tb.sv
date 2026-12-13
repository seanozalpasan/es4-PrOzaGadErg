// Self-checking testbench for slot_manager. Fast: the saver and loader are
// stand-ins (busy for 40 clocks, then a done/failed/bad pulse), and the
// autosave period is 1000 clocks (CLK_HZ 1 MHz, AUTOSAVE_MS 1).
`timescale 1ns/1ps

module slot_manager_tb;

    logic clk = 0, rst = 1;
    logic nextBtn = 0, saveBtn = 0, edit = 0, fsReady = 0, clearBusy = 0;
    logic saveStart, loadStart;
    logic saveBusy = 0, saveDone = 0, saveFailed = 0;
    logic loadBusy = 0, loadDone = 0, loadBad = 0, loadFailed = 0;
    logic [3:0] lookupSlot, slot;
    logic [1:0] file;
    logic sdMode, busy;
    int errors = 0;

    slot_manager #(.CLK_HZ(1_000_000), .AUTOSAVE_MS(1)) dut (.*);

    always #5 clk = ~clk;

    // ---- stand-in saver / loader ----
    int saves = 0, loads = 0;
    logic [3:0] lastSaveSlot, lastLoadSlot;
    logic failNextSave = 0, failNextLoad = 0, badNextLoad = 0;

    always @(posedge clk) begin
        if (saveStart) begin
            saves++;
            lastSaveSlot = lookupSlot;
            fork begin
                #1 saveBusy = 1;
                repeat (40) @(posedge clk);
                #1 saveBusy = 0;
                if (failNextSave) begin saveFailed = 1; failNextSave = 0; end
                else saveDone = 1;
                @(posedge clk); #1 saveDone = 0; saveFailed = 0;
            end join_none
        end
        if (loadStart) begin
            loads++;
            lastLoadSlot = lookupSlot;
            fork begin
                #1 loadBusy = 1;
                repeat (40) @(posedge clk);
                #1 loadBusy = 0;
                if (failNextLoad) begin loadFailed = 1; failNextLoad = 0; end
                else if (badNextLoad) begin loadBad = 1; badNextLoad = 0; end
                else loadDone = 1;
                @(posedge clk); #1 loadDone = 0; loadFailed = 0; loadBad = 0;
            end join_none
        end
    end

    task automatic check(input string name, input logic ok);
        if (ok) $display("PASS: %s", name);
        else begin $display("FAIL: %s", name); errors++; end
    endtask

    // One task per input (Icarus can't pass a signal by reference).
    task automatic pressNext(); @(negedge clk) nextBtn = 1; @(negedge clk) nextBtn = 0; endtask
    task automatic pressSave(); @(negedge clk) saveBtn = 1; @(negedge clk) saveBtn = 0; endtask
    task automatic doEdit();    @(negedge clk) edit    = 1; @(negedge clk) edit    = 0; endtask

    task automatic settle(); repeat (150) @(posedge clk); endtask

    initial begin
        int s0, l0;
        repeat (3) @(posedge clk);
        rst = 0;

        // ---- fallback: 3 canvases, no SD traffic ----
        check("no card: fallback mode, file 0", !sdMode && file == 0);
        pressNext(); settle(); check("no card: next -> file 1", file == 1);
        pressNext(); settle(); pressNext(); settle();
        check("no card: wraps to file 0 after 3", file == 0);
        doEdit(); repeat (2500) @(posedge clk);
        check("no card: no saves or loads", saves == 0 && loads == 0);

        // ---- card arrives: slot 1 is loaded ----
        fsReady = 1; pressNext(); pressNext();   // fallback file 2
        settle();
        check("card ready: one load, of slot 1", loads == 1 && lastLoadSlot == 0);
        check("card ready: SD mode, working canvas file 0, slot 1, idle",
              sdMode && file == 0 && slot == 0 && !busy);

        // ---- switch without changes: no save ----
        s0 = saves; l0 = loads;
        pressNext(); settle();
        check("next, unchanged: no save, loads slot 2", saves == s0 && loads == l0 + 1 && lastLoadSlot == 1 && slot == 1);
        repeat (2500) @(posedge clk);
        check("unchanged: no autosave", saves == s0);

        // ---- switch after drawing: save, then load ----
        doEdit();
        s0 = saves; l0 = loads;
        pressNext(); settle();
        check("next, drawn: saves slot 2 first, then loads slot 3",
              saves == s0 + 1 && lastSaveSlot == 1 && loads == l0 + 1 && lastLoadSlot == 2 && slot == 2);

        // ---- autosave ----
        doEdit();
        s0 = saves;
        repeat (1200) @(posedge clk);
        check("drawn: autosave within one period, into slot 3", saves == s0 + 1 && lastSaveSlot == 2);
        repeat (2500) @(posedge clk);
        check("after the autosave: no more saves", saves == s0 + 1);

        // ---- save button ----
        s0 = saves;
        pressSave(); settle();
        check("save button: saves the current slot", saves == s0 + 1 && lastSaveSlot == 2);

        // ---- save fails: still dirty, saved again later ----
        doEdit(); failNextSave = 1;
        s0 = saves;
        repeat (2300) @(posedge clk);
        check("failed save: retried at the next autosave", saves == s0 + 2);

        // ---- wrap 16 -> 1 ----
        while (slot != 4'd15) begin pressNext(); settle(); end
        pressNext(); settle();
        check("slot 16 -> next -> slot 1", slot == 0 && lastLoadSlot == 0);

        // ---- card gone: switching ignored, drawing kept dirty ----
        fsReady = 0; doEdit();
        l0 = loads; s0 = saves;
        pressNext(); repeat (2500) @(posedge clk);
        check("card gone: no switch, no save attempts", slot == 0 && loads == l0 && saves == s0 && sdMode);
        fsReady = 1; repeat (1200) @(posedge clk);
        check("card back: the drawing is autosaved", saves == s0 + 1 && lastSaveSlot == 0);

        // ---- load fails: retried, slot changes only when it worked ----
        failNextLoad = 1; l0 = loads;
        pressNext(); repeat (60) @(posedge clk);
        check("failed load: slot not changed yet", slot == 0);
        settle();
        check("failed load: retried and finished", loads == l0 + 2 && slot == 1);

        // ---- foreign file: skipped, then not autosaved over ----
        badNextLoad = 1; s0 = saves;
        pressNext(); settle(); repeat (2500) @(posedge clk);
        check("foreign file: moves to slot 3, does not overwrite it", slot == 2 && saves == s0);

        // ---- a canvas clear is running: the save waits for it ----
        clearBusy = 1; s0 = saves;
        pressSave(); repeat (300) @(posedge clk);
        check("clear running: save waits", saves == s0);
        clearBusy = 0; settle();
        check("clear finished: the save starts", saves == s0 + 1);

        if (errors == 0) $display("ALL TESTS PASSED");
        else             $display("%0d TEST(S) FAILED", errors);
        $finish;
    end

endmodule
