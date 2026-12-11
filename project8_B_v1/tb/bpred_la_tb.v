`timescale 1ns / 1ps
// Unit test for the bpred lookahead port: valid/tag checks, counter state,
// independence from the fetch lookup, update/lookup coincidence, and the
// o_update_changed flag.
// run: iverilog -g2012 -s bpred_la_tb tb/bpred_la_tb.v rtl/branch_predictor.v
module bpred_la_tb;
    reg clk = 0, rst = 1;
    always #5 clk = ~clk;
    reg [31:0] fetch_pc = 0, la_pc = 0, upd_pc = 0, upd_tgt = 0;
    reg upd = 0, taken = 0;
    wire pred_taken, la_hit, la_taken, changed;
    wire [31:0] pred_target, la_target;
    wire [1:0] la_state;
    bpred dut (.i_clk(clk), .i_rst(rst), .i_fetch_pc(fetch_pc), .o_pred_taken(pred_taken),
               .o_pred_target(pred_target), .i_update(upd), .i_update_pc(upd_pc), .i_taken(taken),
               .i_target(upd_tgt), .i_la_pc(la_pc), .o_la_hit(la_hit), .o_la_target(la_target),
               .o_la_state(la_state), .o_la_taken(la_taken), .o_update_changed(changed));

    integer errors = 0;
    task chk(input c, input [255:0] m);
        if (!c) begin errors = errors + 1; $display("FAIL: %0s", m); end
    endtask
    task update(input [31:0] pc, input t, input [31:0] tgt);
        begin
            @(negedge clk); upd = 1; upd_pc = pc; taken = t; upd_tgt = tgt;
            #1;
        end
    endtask
    task endupd; begin @(posedge clk); #1 upd = 0; end endtask

    initial begin
        repeat (3) @(posedge clk); #1 rst = 0;
        // reset state: nothing valid
        la_pc = 32'h108; #1;
        chk(!la_hit && !la_taken && la_state == 2'b01, "reset: invalid entry, state WNT");

        // first taken update: BTB entry appears, counter WNT->WT (MSB flips)
        update(32'h108, 1, 32'h300); chk(changed, "new BTB entry / MSB flip flagged"); endupd;
        la_pc = 32'h108; #1;
        chk(la_hit && la_target == 32'h300 && la_state == 2'b10 && la_taken, "weakly taken lookahead hit");
        // independent of the fetch lookup
        fetch_pc = 32'h10C; #1;
        chk(!pred_taken, "fetch lookup of another index unaffected");
        fetch_pc = 32'h108; #1;
        chk(pred_taken && pred_target == 32'h300, "fetch lookup still works");

        // tag mismatch: same index (pc[5:2]) different upper bits
        la_pc = 32'h108 + 32'h40; #1;
        chk(!la_hit && !la_taken, "tag mismatch is a miss");
        la_pc = 32'h10C; #1;
        chk(!la_hit, "different index, invalid entry");

        // second taken update: counter WT->T. MSB unchanged, BTB entry identical -> not a prediction change
        update(32'h108, 1, 32'h300); chk(!changed, "saturating step without a prediction change"); endupd;
        la_pc = 32'h108; #1;
        chk(la_hit && la_state == 2'b11, "strongly taken");

        // simultaneous update (not taken) and lookup of the same entry: lookup sees the old value
        la_pc = 32'h108;
        update(32'h108, 0, 32'h10C); #1;
        chk(la_state == 2'b11 && la_hit, "coincident lookup returns the pre-update entry");
        chk(!changed, "T->WT keeps MSB");
        endupd; #1;
        chk(la_state == 2'b10, "update visible the next cycle");

        // not-taken update flipping MSB is a prediction change; BTB entry untouched
        update(32'h108, 0, 32'h10C); chk(changed, "WT->WNT flips MSB"); endupd;
        la_pc = 32'h108; #1;
        chk(la_hit && !la_taken && la_state == 2'b01, "BTB entry stays valid, predicts not taken");

        // new target for the same entry is a change
        update(32'h108, 1, 32'h400); chk(changed, "target change flagged"); endupd;
        la_pc = 32'h108; #1;
        chk(la_target == 32'h400, "target updated");

        $display("RESULT bpred_la_tb errors=%0d %0s", errors, errors == 0 ? "PASS" : "FAIL");
        $finish;
    end
endmodule
