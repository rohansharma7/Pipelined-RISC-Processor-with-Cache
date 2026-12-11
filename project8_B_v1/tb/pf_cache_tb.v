`timescale 1ns / 1ps
// Directed tests for the B_v1 prefetch machinery (cache + prefetcher + the
// real memory model). The branch predictor is replaced by a small table so
// each scenario controls exactly what the lookahead sees. A scoreboard checks
// every instruction-memory response: right owner (prefetcher vs. demand
// refill) and right data. A fetch driver models the hart's request protocol.
//
// run:  tb/run_pf_cache_tb.sh
module pf_cache_tb;
    parameter LAT = 4;
    parameter INT = 2;
    parameter ER  = 1;     // EARLY_RESTART override

    reg clk = 0, rst = 1;
    always #5 clk = ~clk;

    // ---- DUT + memory ---------------------------------------------------
    wire        mem_ready, mem_valid, mem_ren, mem_wen;
    wire [31:0] mem_addr, mem_rdata, mem_wdata;
    reg  [31:0] req_addr = 0;
    reg         req_ren = 0;
    wire        busy;
    wire [31:0] res_rdata;
    wire [31:0] la_pc;
    reg         la_hit;
    reg  [31:0] la_target;
    reg  [1:0]  la_state;
    reg         fetch_adv = 0, resync = 0, stop = 0;
    reg  [31:0] pc_next = 0;

    memory #(.SIZE(4096), .LATENCY(LAT), .INTERVAL(INT)) mem (
        .i_clk(clk), .i_rst(rst), .o_ready(mem_ready), .i_addr(mem_addr),
        .i_ren(mem_ren), .i_wen(1'b0), .i_mask(4'hF), .i_wdata(32'h0),
        .o_valid(mem_valid), .o_rdata(mem_rdata));

    cache dut (
        .i_clk(clk), .i_rst(rst),
        .i_mem_ready(mem_ready), .o_mem_addr(mem_addr), .o_mem_ren(mem_ren),
        .o_mem_wen(mem_wen), .o_mem_wdata(mem_wdata),
        .i_mem_rdata(mem_rdata), .i_mem_valid(mem_valid),
        .o_busy(busy), .i_req_addr(req_addr), .i_req_ren(req_ren), .i_req_wen(1'b0),
        .i_req_mask(4'hF), .i_req_wdata(32'h0), .o_res_rdata(res_rdata),
        .o_la_pc(la_pc), .i_la_hit(la_hit), .i_la_target(la_target), .i_la_state(la_state),
        .i_fetch_adv(fetch_adv), .i_resync(resync), .i_pc_next(pc_next), .i_stop(stop));

    defparam dut.i_pf.EARLY_RESTART = ER;

    function [31:0] pat(input [31:0] a);
        pat = {(a[15:0] ^ 16'h5A5A), ~a[15:0]};
    endfunction

    integer i;
    initial for (i = 0; i < 4096; i = i + 4) begin
        mem.mem[i]   = pat(i) >> 0;
        mem.mem[i+1] = pat(i) >> 8;
        mem.mem[i+2] = pat(i) >> 16;
        mem.mem[i+3] = pat(i) >> 24;
    end

    // ---- branch predictor model (full-tag table) -------------------------
    reg [31:0] bt_pc [0:15];
    reg [31:0] bt_tgt[0:15];
    reg [1:0]  bt_st [0:15];
    integer    bt_n = 0;
    integer    k;
    always @* begin
        la_hit = 0; la_target = 0; la_state = 0;
        for (k = 0; k < bt_n; k = k + 1)
            if (bt_pc[k] == la_pc) begin la_hit = 1; la_target = bt_tgt[k]; la_state = bt_st[k]; end
    end
    task set_branch(input [31:0] pc, input [31:0] tgt, input [1:0] st);
        begin bt_pc[bt_n] = pc; bt_tgt[bt_n] = tgt; bt_st[bt_n] = st; bt_n = bt_n + 1; end
    endtask

    // ---- scoreboard / monitors ------------------------------------------
    integer errors = 0, checks = 0;
    task chk(input cond, input [255:0] msg);
        begin
            checks = checks + 1;
            if (!cond) begin
                errors = errors + 1;
                $display("  FAIL t=%0t: %0s", $time, msg);
            end
        end
    endtask

    integer reqcnt [0:1023];       // reads accepted per word index
    integer total_req, total_pf_req, order_n;
    reg [31:0] q_addr [0:63];
    reg        q_pf   [0:63];
    integer    q_h, q_t;
    reg [31:0] order [0:255];
    reg        order_pf [0:255];
    integer    pf_busy_cycles;

    wire pf_ren = dut.pf_mem_ren;
    wire cache_ren = dut.cache_mem_ren;

    task clear_stats;
        begin
            for (i = 0; i < 1024; i = i + 1) reqcnt[i] = 0;
            total_req = 0; total_pf_req = 0; order_n = 0; q_h = 0; q_t = 0; pf_busy_cycles = 0;
        end
    endtask

    always @(posedge clk) begin
        if (!rst) begin
            // arbitration invariants
            if (pf_ren & cache_ren) chk(0, "pf and cache both issue");
            if (pf_ren & (dut.curr_state == 3'd1 | dut.curr_state == 3'd2 | dut.curr_state == 3'd3))
                chk(0, "pf issues during demand refill");
            if (pf_ren & dut.miss) chk(0, "pf issues on a demand miss cycle");
            if (mem_ren & !mem_ready) chk(0, "ren without ready");
            if (dut.i_pf.la_dist > 12) chk(0, "lookahead distance above 12");
            if (dut.i_pf.inflight > 4) chk(0, "inflight overflow");
            if (pf_ren) pf_busy_cycles = pf_busy_cycles + 1;
            // push accepted reads
            if (mem_ren & mem_ready) begin
                reqcnt[mem_addr[11:2]] = reqcnt[mem_addr[11:2]] + 1;
                total_req = total_req + 1;
                if (pf_ren) total_pf_req = total_pf_req + 1;
                order[order_n] = mem_addr; order_pf[order_n] = pf_ren; order_n = order_n + 1;
                q_addr[q_t % 64] = mem_addr; q_pf[q_t % 64] = pf_ren; q_t = q_t + 1;
            end
            // check responses: owner and data
            if (mem_valid) begin
                if (q_h == q_t) chk(0, "response without request");
                else begin
                    chk(mem_rdata === pat(q_addr[q_h % 64]), "response data mismatch");
                    chk(dut.pf_resp_owned === q_pf[q_h % 64], "response owner mismatch");
                    q_h = q_h + 1;
                end
            end
        end
    end

    // ---- hart-like driver --------------------------------------------------
    integer f_stall;
    reg [31:0] f_data;
    reg [3:0]  f_wv_at_req;
    task fetch(input [31:0] addr);
        begin : fetch_body
            @(negedge clk);
            req_addr = addr; req_ren = 1; fetch_adv = 1; pc_next = addr + 4;
            #4;
            f_stall = 0;
            f_wv_at_req = dut.i_pf.word_valid;
            while (busy) begin
                @(negedge clk); req_ren = 0; fetch_adv = 0; #4;
                f_stall = f_stall + 1;
                if (f_stall > 400) begin
                    chk(0, "fetch hung");
                    disable fetch_body;
                end
            end
            f_data = res_rdata;
            chk(f_data === pat(addr), "fetched data wrong");
            @(posedge clk); #1 req_ren = 0; fetch_adv = 0;
        end
    endtask

    task redirect(input [31:0] npc);
        begin
            @(negedge clk); resync = 1; pc_next = npc;
            @(posedge clk); #1 resync = 0;
        end
    endtask

    task idle(input integer n);
        begin repeat (n) @(posedge clk); #1; end
    endtask

    task do_reset;
        begin
            @(negedge clk); rst = 1; req_ren = 0; fetch_adv = 0; resync = 0;
            idle(3);
            @(negedge clk); rst = 0;
            bt_n = 0;
            clear_stats;
            idle(1);
        end
    endtask

    function line_cached(input [31:0] a);
        reg [4:0] s; reg [22:0] t;
        begin
            s = a[8:4]; t = a[31:9];
            line_cached = (dut.valid0[s] & (dut.tags0[s] == t)) | (dut.valid1[s] & (dut.tags1[s] == t));
        end
    endfunction

    task wait_buf_complete;
        integer n;
        begin
            n = 0;
            while (!(dut.i_pf.buf_valid && dut.i_pf.word_valid == 4'hF) && n < 300) begin @(posedge clk); n = n + 1; end
            #1;
        end
    endtask

    // =====================================================================
    // scenarios
    // =====================================================================
    task s01_strong_taken;  // 1,10: strongly taken, valid BTB, uncached target; demand matches completed line
        begin
            $display("S01 strong taken / completed-line demand");
            do_reset; set_branch(32'h100, 32'h300, 2'b11);
            redirect(32'h100);
            wait_buf_complete;
            chk(dut.i_pf.buf_valid && dut.i_pf.buf_line == 28'h30, "line 0x300 buffered");
            chk(dut.i_pf.word_valid == 4'hF, "line complete");
            chk(total_pf_req == 4 && total_req == 4, "exactly four speculative reads");
            chk(!line_cached(32'h300), "no speculative install into the cache");
            fetch(32'h300);
            chk(f_stall == 0, "demand on completed prefetched line does not stall");
            idle(3);
            chk(line_cached(32'h300), "demand-driven install after consumption");
            chk(!dut.i_pf.buf_valid, "buffer freed after install");
            fetch(32'h304); chk(f_stall == 0, "hit after install");
            fetch(32'h30C); chk(f_stall == 0, "hit after install");
            chk(total_req == 4, "no extra memory traffic");
        end
    endtask

    task s02_weak_taken;  // 2: weakly taken redirects lookahead, no prefetch
        begin
            $display("S02 weakly taken");
            do_reset; set_branch(32'h100, 32'h300, 2'b10);
            redirect(32'h100); idle(30);
            chk(total_req == 0 && !dut.i_pf.buf_valid, "no prefetch for state 10");
            chk(la_pc == 32'h300 + 4 * 11 && dut.i_pf.la_dist == 12, "lookahead followed the weak branch to 0x300");
        end
    endtask

    task s03_no_btb;  // 3: invalid BTB entry / sequential walk
        begin
            $display("S03 no BTB entry");
            do_reset;
            redirect(32'h100); idle(30);
            chk(total_req == 0, "no traffic without a prediction");
            chk(la_pc == 32'h100 + 4 * 12 && dut.i_pf.la_dist == 12, "sequential walk, capped at 12");
        end
    endtask

    task s04_target_cached;  // 4: target already in the icache
        begin
            $display("S04 target already cached");
            do_reset;
            fetch(32'h300); idle(5);
            chk(total_req == 4, "demand refill only");
            set_branch(32'h100, 32'h300, 2'b11);
            redirect(32'h100); idle(30);
            chk(total_req == 4 && !dut.i_pf.buf_valid, "no prefetch of a cached line");
            // target inside a cached line (different word)
            bt_n = 0; set_branch(32'h100, 32'h308, 2'b11);
            redirect(32'h100); idle(30);
            chk(total_req == 4 && !dut.i_pf.buf_valid, "no prefetch for target within a cached line");
        end
    endtask

    integer d;
    task s05_duplicate;  // 5: duplicate candidates (demand refill of the same line, loops)
        begin
            $display("S05 duplicate candidates");
            for (d = 0; d < 9; d = d + 1) begin
                do_reset; set_branch(32'h100, 32'h300, 2'b11);
                redirect(32'h100); repeat (d) @(negedge clk);
                fetch(32'h300); fetch(32'h304); fetch(32'h308); fetch(32'h30C);
                idle(40);
                chk(reqcnt[32'h300 >> 2] == 1 && reqcnt[32'h304 >> 2] == 1 &&
                    reqcnt[32'h308 >> 2] == 1 && reqcnt[32'h30C >> 2] == 1, "each word of the line read once");
                chk(total_req == 4, "no duplicate refill of the same line");
            end
            // loop back to an already-consumed line
            do_reset; set_branch(32'h100, 32'h300, 2'b11); set_branch(32'h30C, 32'h300, 2'b11);
            redirect(32'h100); wait_buf_complete;
            fetch(32'h300); fetch(32'h304); fetch(32'h308); fetch(32'h30C);
            idle(40);
            chk(total_req == 4 && !dut.i_pf.buf_valid, "loop to cached line produces no traffic");
        end
    endtask

    task s06_retention;  // 6: completed line retained
        reg [31:0] p, dd;
        begin
            $display("S06 retention");
            do_reset; set_branch(32'h100, 32'h300, 2'b11);
            redirect(32'h100); wait_buf_complete;
            p = la_pc; dd = dut.i_pf.la_dist;
            idle(150);
            chk(dut.i_pf.buf_valid && dut.i_pf.word_valid == 4'hF && dut.i_pf.buf_line == 28'h30, "line retained");
            chk(la_pc == p && dut.i_pf.la_dist == dd, "lookahead suspended while buffer is full");
            chk(total_req == 4, "no further requests");
            chk(dut.i_pf.buf_data[0] === pat(32'h300) && dut.i_pf.buf_data[3] === pat(32'h30C), "buffer data intact");
            chk(!line_cached(32'h300), "retained line is not installed speculatively");
        end
    endtask

    task s07_max_distance;  // 7: distance cap and resume
        integer j;
        begin
            $display("S07 max distance");
            do_reset;
            redirect(32'h400); idle(40);
            chk(dut.i_pf.la_dist == 12 && la_pc == 32'h400 + 48, "stops at 12 instructions");
            idle(10);
            chk(dut.i_pf.la_dist == 12 && la_pc == 32'h400 + 48, "stays suspended");
            // fetch advances 5 consecutive cycles: lookahead resumes and keeps 11..12 ahead
            for (j = 0; j < 5; j = j + 1) begin
                @(negedge clk); fetch_adv = 1; pc_next = 32'h400 + 4 * (j + 1);
                @(posedge clk); #1 fetch_adv = 0;
                chk(dut.i_pf.la_dist >= 11 && dut.i_pf.la_dist <= 12, "distance stays bounded while fetch advances");
            end
            idle(10);
            chk(dut.i_pf.la_dist == 12 && la_pc == 32'h400 + 4 * (12 + 5), "distance restored and path position correct");
        end
    endtask

    task s08_stall_advance;  // 8: lookahead advances while the processor is stalled on a demand miss
        begin
            $display("S08 lookahead during stall");
            do_reset;
            redirect(32'h600);
            fetch(32'h700);
            chk(f_stall > 0, "cold miss stalls");
            chk(dut.i_pf.la_dist >= 3, "lookahead advanced during the stall");
        end
    endtask

    task s09_loops;  // 9: backward branches and loops
        begin
            $display("S09 loops");
            do_reset; set_branch(32'h10C, 32'h100, 2'b10);
            redirect(32'h100); idle(40);
            chk(dut.i_pf.la_dist == 12 && la_pc == 32'h100, "12 steps around a 4-instruction loop (distance counts steps, not addresses)");
            chk(total_req == 0, "weak loop branch: no prefetch");
            do_reset; set_branch(32'h10C, 32'h100, 2'b11);
            redirect(32'h100); idle(150);
            chk(total_req == 4 && reqcnt[32'h100 >> 2] == 1, "strong loop branch: line fetched once, not once per iteration");
        end
    endtask

    task s11_partial_line;  // 11, 12: demand on a partially received line, early restart
        reg [3:0] wv;
        begin
            $display("S11 partial line (ER=%0d)", ER);
            do_reset; set_branch(32'h100, 32'h300, 2'b11);
            redirect(32'h100);
            while (!(dut.i_pf.buf_valid && dut.i_pf.word_valid != 4'h0)) @(negedge clk);
            wv = dut.i_pf.word_valid;
            fetch(32'h300);
            if (ER != 0) begin
                chk(f_stall == 0, "early restart delivers the received word without waiting");
                chk(dut.i_pf.word_valid != 4'hF, "word 0 delivered before the line completed");
            end else begin
                chk(dut.i_pf.word_valid == 4'hF, "ER disabled: waits for the entire line");
            end
            chk(reqcnt[32'h300 >> 2] == 1, "received word is not requested again");
            fetch(32'h304); fetch(32'h308); fetch(32'h30C);
            idle(10);
            chk(total_req == 4 && total_pf_req == 4, "merged: one read per word, no restart");
            chk(line_cached(32'h300), "line installed after completion");
        end
    endtask

    task s13_not_yet_arrived;  // 13: demand for a word that has not arrived
        begin
            $display("S13 word not yet arrived");
            do_reset; set_branch(32'h100, 32'h300, 2'b11);
            redirect(32'h100);
            while (!(dut.i_pf.buf_valid && dut.i_pf.issue_cnt != 0)) @(negedge clk);
            fetch(32'h30C);
            chk(f_stall > 0, "stalls until the word arrives");
            chk(dut.i_pf.word_valid[3], "word 3 present at delivery");
            chk(reqcnt[32'h30C >> 2] == 1, "no duplicate read");
            fetch(32'h300); fetch(32'h304); fetch(32'h308);
            idle(10);
            chk(total_req == 4, "four reads in total");
        end
    endtask

    task s14_unrelated_miss;  // 14: unrelated demand miss interrupts a speculative refill
        begin
            $display("S14 unrelated demand miss");
            do_reset; set_branch(32'h100, 32'h300, 2'b11);
            redirect(32'h100);
            while (!(dut.i_pf.buf_valid && dut.i_pf.issue_cnt >= 2)) @(negedge clk);
            fetch(32'h700);
            chk(f_stall > 0, "demand miss stalls while draining");
            fetch(32'h704); fetch(32'h708); fetch(32'h70C);
            idle(80);
            chk(reqcnt[32'h700 >> 2] == 1 && reqcnt[32'h70C >> 2] == 1, "demand line read once");
            chk(!dut.i_pf.buf_valid || dut.i_pf.buf_data[0] === pat(32'h300), "in-flight speculative responses stay with the buffer");
            chk(!dut.i_pf.buf_valid || dut.i_pf.word_valid == 4'hF, "speculative line completes afterwards");
            chk(line_cached(32'h700), "demand line installed");
            chk(total_req == 8, "8 reads in total, none duplicated");
        end
    endtask

    task s15_redirect_late_response;  // 15, 16: obsolete speculative response after a redirect
        begin
            $display("S15 redirect during speculative refill");
            do_reset; set_branch(32'h100, 32'h300, 2'b11);
            redirect(32'h100);
            while (!(dut.i_pf.buf_valid && dut.i_pf.inflight != 0 && dut.i_pf.issue_cnt >= 2)) @(negedge clk);
            redirect(32'h500);
            idle(2);
            chk(!dut.i_pf.buf_valid, "obsolete line invalidated");
            chk(dut.i_pf.la_pc >= 32'h500 && dut.i_pf.la_pc < 32'h500 + 64, "lookahead restarted at the corrected path");
            fetch(32'h500);   // while stale responses may still be returning
            fetch(32'h504); fetch(32'h508); fetch(32'h50C);
            idle(40);
            chk(!dut.i_pf.buf_valid || dut.i_pf.buf_line != 28'h30, "stale line never reappears");
            // the stale address now misses and refills correctly
            fetch(32'h300);
            fetch(32'h304);
            idle(20);
            chk(dut.i_pf.inflight == 0, "all speculative reads drained");
        end
    endtask

    task s16_redirect_keeps_wanted_line;  // redirect to the buffered line keeps it
        begin
            $display("S16 redirect to the prefetched line");
            do_reset; set_branch(32'h100, 32'h300, 2'b11);
            redirect(32'h100); wait_buf_complete;
            redirect(32'h304);
            idle(3);
            chk(dut.i_pf.buf_valid && dut.i_pf.buf_line == 28'h30, "line wanted by the corrected path is kept");
            fetch(32'h304); chk(f_stall == 0, "served from the buffer");
            idle(3);
            chk(total_req == 4, "no refetch");
        end
    endtask

    task s18_reset_active;  // 18: reset during an active speculative refill
        begin
            $display("S18 reset during speculative refill");
            do_reset; set_branch(32'h100, 32'h300, 2'b11);
            redirect(32'h100);
            while (!(dut.i_pf.buf_valid && dut.i_pf.inflight != 0)) @(negedge clk);
            @(negedge clk); rst = 1; idle(3); @(negedge clk); rst = 0; clear_stats; idle(2);
            chk(!dut.i_pf.buf_valid && dut.i_pf.inflight == 0 && !dut.i_pf.cand_valid, "prefetcher state cleared");
            chk(dut.i_pf.la_pc <= 32'h10 && dut.i_pf.la_dist <= 2, "lookahead restarted at the reset address");
            bt_n = 0;
            fetch(32'h200); fetch(32'h204);
            idle(20);
            chk(total_req == 4, "post-reset refill clean");
        end
    endtask

    task s19_hits_during_spec;  // 19: ordinary hits are not stalled by speculative activity
        integer j, stalls;
        begin
            $display("S19 cache hits during speculation");
            do_reset; set_branch(32'h4C, 32'h300, 2'b11);
            fetch(32'h40); fetch(32'h44); fetch(32'h48); fetch(32'h4C);
            stalls = 0;
            for (j = 0; j < 24; j = j + 1) begin
                fetch(32'h40 + 4 * (j % 4));
                stalls = stalls + f_stall;
            end
            chk(stalls == 0, "hits never stall");
            chk(total_pf_req > 0 || dut.i_pf.buf_valid, "prefetch was active during the hits");
        end
    endtask

    task s20_stop;  // no speculation after trap/ebreak
        begin
            $display("S20 stop");
            do_reset; set_branch(32'h100, 32'h300, 2'b11);
            stop = 1; redirect(32'h100); idle(60);
            chk(total_req == 0 && !dut.i_pf.buf_valid, "stopped fetch starts no prefetch");
            stop = 0;
        end
    endtask

    initial begin
        clear_stats;
        idle(4); rst = 0;
        s01_strong_taken;
        s02_weak_taken;
        s03_no_btb;
        s04_target_cached;
        s05_duplicate;
        s06_retention;
        s07_max_distance;
        s08_stall_advance;
        s09_loops;
        s11_partial_line;
        s13_not_yet_arrived;
        s14_unrelated_miss;
        s15_redirect_late_response;
        s16_redirect_keeps_wanted_line;
        s18_reset_active;
        s19_hits_during_spec;
        s20_stop;
        $display("RESULT LAT=%0d INT=%0d ER=%0d checks=%0d errors=%0d %0s", LAT, INT, ER, checks, errors,
                 errors == 0 ? "PASS" : "FAIL");
        $finish;
    end

    initial begin
        #50000000;
        $display("GLOBAL TIMEOUT");
        $finish;
    end
endmodule
