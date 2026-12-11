`timescale 1ns/1ps

module dcache_younger_load_tb;
    reg clk = 1'b0;
    always #5 clk = ~clk;

    reg rst = 1'b1;
    reg mem_ready = 1'b0;
    reg [31:0] mem_rdata = 32'd0;
    reg mem_valid = 1'b0;
    reg [31:0] req_addr = 32'd0;
    reg req_ren = 1'b0;
    reg req_wen = 1'b0;
    reg req_pending = 1'b0;
    reg [3:0] req_mask = 4'hf;
    reg [31:0] req_wdata = 32'd0;

    wire [31:0] mem_addr;
    wire mem_ren, mem_wen, busy;
    wire req_accept, op_complete, early_complete;
    wire [31:0] mem_wdata, res_rdata;
    integer read_count = 0;
    integer cycle_count = 0;
    integer case_id = -1;
    integer accepted_transactions = 0;
    integer completed_transactions = 0;

    dcache #(.DCACHE_EARLY_RESTART_ENABLE(1'b1)) dut (
        .i_clk(clk),
        .i_rst(rst),
        .i_mem_ready(mem_ready),
        .o_mem_addr(mem_addr),
        .o_mem_ren(mem_ren),
        .o_mem_wen(mem_wen),
        .o_mem_wdata(mem_wdata),
        .i_mem_rdata(mem_rdata),
        .i_mem_valid(mem_valid),
        .o_busy(busy),
        .o_req_accept(req_accept),
        .i_req_pending(req_pending),
        .o_op_complete(op_complete),
        .o_early_complete(early_complete),
        .i_req_addr(req_addr),
        .i_req_ren(req_ren),
        .i_req_wen(req_wen),
        .i_req_mask(req_mask),
        .i_req_wdata(req_wdata),
        .o_res_rdata(res_rdata)
    );

    always @(posedge clk) begin
        if (rst) begin
            read_count = 0;
            cycle_count = 0;
        end else begin
            cycle_count = cycle_count + 1;
            if (mem_ren && mem_ready)
                read_count = read_count + 1;
            if (mem_wen)
                $fatal(1, "unexpected backing write in load-interlock test");
        end
    end

    function automatic [31:0] backing_word(input [31:0] address);
        backing_word = 32'hA5000000 ^ address;
    endfunction

    task automatic reset_cache;
        begin
            @(negedge clk);
            rst = 1'b1;
            req_addr = 32'd0;
            req_ren = 1'b0;
            req_wen = 1'b0;
            req_pending = 1'b0;
            mem_ready = 1'b0;
            mem_valid = 1'b0;
            @(posedge clk);
            #1;
            if (dut.curr_state !== 2'd0 || dut.refill_line !== 28'd0 ||
                dut.refill_word !== 2'd0 || dut.early_done !== 1'b0 ||
                dut.word_k !== 2'd0 || dut.send_word !== 2'd0 ||
                dut.refill_assert_active !== 1'b0)
                $fatal(1, "reset failed to clear D-cache transaction ownership");
            @(negedge clk);
            rst = 1'b0;
            accepted_transactions = 0;
            completed_transactions = 0;
        end
    endtask

    task automatic accept_miss(input [31:0] address);
        begin
            @(negedge clk);
            req_addr = address;
            req_ren = 1'b1;
            req_wen = 1'b0;
            mem_ready = 1'b0;
            mem_valid = 1'b0;
            #1;
            if (!req_accept || op_complete || !busy)
                $fatal(1, "original backing load miss was not accepted exactly once");
            accepted_transactions = accepted_transactions + 1;
            @(posedge clk);
            #1;
            req_pending = 1'b1;
            @(negedge clk);
            req_ren = 1'b0;
            if (dut.curr_state !== 2'd1 ||
                dut.refill_line !== address[31:4] ||
                dut.refill_word !== address[3:2])
                $fatal(1, "original refill identity was not captured");
        end
    endtask

    task automatic issue_four_reads(input [27:0] line_id);
        integer word_id;
        begin
            for (word_id = 0; word_id < 4; word_id = word_id + 1) begin
                mem_ready = 1'b1;
                #1;
                if (!mem_ren || mem_addr !== {line_id, word_id[1:0], 2'b00})
                    $fatal(1, "refill request did not use its captured identity");
                @(posedge clk);
                #1;
                @(negedge clk);
            end
            mem_ready = 1'b0;
            if (dut.curr_state !== 2'd2)
                $fatal(1, "D-cache did not wait for all four refill responses");
        end
    endtask

    task automatic respond_word(input [27:0] line_id, input [1:0] word_id);
        begin
            mem_valid = 1'b1;
            mem_rdata = backing_word({line_id, word_id, 2'b00});
            #1;
            if (dut.word_k !== word_id)
                $fatal(1, "refill response counter lost ordering");
        end
    endtask

    task automatic finish_prefill(input [31:0] address);
        integer word_id;
        reg [27:0] line_id;
        begin
            line_id = address[31:4];
            accept_miss(address);
            issue_four_reads(line_id);
            for (word_id = 0; word_id < 4; word_id = word_id + 1) begin
                @(negedge clk);
                respond_word(line_id, word_id[1:0]);
                if (word_id == address[3:2]) begin
                    if (!early_complete || !op_complete ||
                        res_rdata !== mem_rdata || !req_pending)
                        $fatal(1, "prefill load did not complete on its requested word");
                    completed_transactions = completed_transactions + 1;
                end else if (early_complete || op_complete) begin
                    $fatal(1, "prefill load completed on the wrong response");
                end
                @(posedge clk);
                #1;
                if (word_id == address[3:2])
                    req_pending = 1'b0;
                mem_valid = 1'b0;
            end
            if (dut.curr_state !== 2'd0 || busy)
                $fatal(1, "prefill refill did not complete");
            if (!(dut.valid0[line_id[4:0]] &&
                  dut.tags0[line_id[4:0]] == line_id[27:5]) &&
                !(dut.valid1[line_id[4:0]] &&
                  dut.tags1[line_id[4:0]] == line_id[27:5]))
                $fatal(1, "prefill line did not become valid");
        end
    endtask

    task automatic check_line_valid(input [31:0] address);
        reg [27:0] line_id;
        begin
            line_id = address[31:4];
            if (!(dut.valid0[line_id[4:0]] &&
                  dut.tags0[line_id[4:0]] == line_id[27:5]) &&
                !(dut.valid1[line_id[4:0]] &&
                  dut.tags1[line_id[4:0]] == line_id[27:5]))
                $fatal(1, "expected line %h is not valid", line_id);
        end
    endtask

    task automatic check_waiting_identity(
        input [27:0] expected_line,
        input [31:0] expected_mru,
        input victim_valid,
        input [27:0] victim_line,
        input [127:0] victim_data
    );
        begin
            if (!req_ren || req_pending || req_accept || op_complete ||
                dut.curr_state == 2'd0 || dut.refill_line !== expected_line ||
                dut.mru !== expected_mru || dut.start_miss || dut.victim_restore)
                $fatal(1, "younger load was accepted or changed refill/replacement ownership");
            if (dut.i_victim.valid !== victim_valid ||
                (victim_valid && (dut.i_victim.line_addr !== victim_line ||
                                  dut.i_victim.line_data !== victim_data)))
                $fatal(1, "unaccepted younger load modified or consumed the victim entry");
            if ((dut.valid0[expected_line[4:0]] &&
                 dut.tags0[expected_line[4:0]] == expected_line[27:5]) ||
                (dut.valid1[expected_line[4:0]] &&
                 dut.tags1[expected_line[4:0]] == expected_line[27:5]))
                $fatal(1, "partially filled line was exposed as valid");
        end
    endtask

    task automatic run_second_miss(input [31:0] address);
        integer word_id;
        reg [27:0] line_id;
        begin
            line_id = address[31:4];
            if (!req_accept || op_complete || !busy ||
                dut.curr_state !== 2'd0 || dut.start_refill !== 1'b1)
                $fatal(1, "uncached younger load did not start at the first available lookup");
            accepted_transactions = accepted_transactions + 1;
            @(posedge clk);
            #1;
            req_pending = 1'b1;
            req_ren = 1'b0;
            if (dut.curr_state !== 2'd1 || dut.refill_line !== line_id)
                $fatal(1, "younger load did not become the next refill owner");
            issue_four_reads(line_id);
            for (word_id = 0; word_id < 4; word_id = word_id + 1) begin
                @(negedge clk);
                respond_word(line_id, word_id[1:0]);
                if (word_id == address[3:2]) begin
                    if (!early_complete || !op_complete ||
                        res_rdata !== mem_rdata || !req_pending)
                        $fatal(1, "younger miss did not complete with its requested word");
                    completed_transactions = completed_transactions + 1;
                end else if (early_complete || op_complete) begin
                    $fatal(1, "younger miss completed on the wrong refill response");
                end
                @(posedge clk);
                #1;
                if (word_id == address[3:2])
                    req_pending = 1'b0;
                mem_valid = 1'b0;
            end
            check_line_valid(address);
        end
    endtask

    task automatic run_interlock_case(
        input integer which,
        input [31:0] original_line_addr,
        input [1:0] original_word,
        input [31:0] younger_addr,
        input integer expect_kind,
        input integer prefill_kind,
        input bit arrive_on_final
    );
        integer word_id;
        integer reads_before;
        integer wait_cycles;
        reg [27:0] line_id;
        reg [31:0] mru_snapshot;
        reg victim_valid_snapshot;
        reg [27:0] victim_line_snapshot;
        reg [127:0] victim_data_snapshot;
        begin
            case_id = which;
            reset_cache();
            if (prefill_kind == 1) begin
                finish_prefill(32'h00000500);
            end else if (prefill_kind == 2) begin
                finish_prefill(32'h00000500);
                finish_prefill(32'h00000700);
            end else if (prefill_kind == 3) begin
                finish_prefill(32'h00000500);
                finish_prefill(32'h00000700);
                finish_prefill(32'h00000900);
                if (!dut.i_victim.valid ||
                    dut.i_victim.line_addr !== 28'h0000050)
                    $fatal(1, "victim test failed to establish the requested victim line");
            end else if (prefill_kind == 4) begin
                finish_prefill(32'h00000510);
            end

            reads_before = read_count;
            line_id = original_line_addr[31:4];
            accept_miss(original_line_addr + {28'd0, original_word, 2'b00});
            mru_snapshot = dut.mru;
            victim_valid_snapshot = dut.i_victim.valid;
            victim_line_snapshot = dut.i_victim.line_addr;
            victim_data_snapshot = dut.i_victim.line_data;
            issue_four_reads(line_id);

            req_ren = 1'b0;
            wait_cycles = 0;
            for (word_id = 0; word_id < 4; word_id = word_id + 1) begin
                @(negedge clk);
                if (word_id == 3 && (arrive_on_final || original_word == 3)) begin
                    req_addr = younger_addr;
                    req_ren = 1'b1;
                end
                respond_word(line_id, word_id[1:0]);
                if (word_id == original_word) begin
                    if (!early_complete || !op_complete || !req_pending ||
                        res_rdata !== mem_rdata)
                        $fatal(1, "original load completed incorrectly at its response edge");
                    completed_transactions = completed_transactions + 1;
                end else if (early_complete || op_complete) begin
                    $fatal(1, "original processor load completed more than once");
                end

                if (req_ren) begin
                    if (req_accept)
                        $fatal(1, "younger load accepted before original refill completion");
                    if (word_id != original_word) begin
                        if (op_complete || early_complete)
                            $fatal(1, "original refill response completed the younger load");
                        check_waiting_identity(line_id, mru_snapshot,
                                               victim_valid_snapshot,
                                               victim_line_snapshot,
                                               victim_data_snapshot);
                        wait_cycles = wait_cycles + 1;
                        if (which == 0)
                            $display("DUT_WAIT_PRE cycle=%0d addr=%08x present=%b accept=%b pending=%b complete=%b early=%b refill_state=%0d line=%07x req_count=%0d resp_count=%0d",
                                     cycle_count, younger_addr, req_ren, req_accept,
                                     req_pending, op_complete, early_complete,
                                     dut.curr_state, dut.refill_line, dut.send_word,
                                     dut.word_k);
                    end
                end

                @(posedge clk);
                #1;
                if (word_id == original_word)
                    req_pending = 1'b0;
                mem_valid = 1'b0;
                if (word_id == original_word && !arrive_on_final &&
                    original_word != 3) begin
                    @(negedge clk);
                    req_addr = younger_addr;
                    req_ren = 1'b1;
                end
            end

            if (dut.curr_state !== 2'd0 || dut.refill_line !== line_id ||
                read_count != reads_before + 4)
                $fatal(1, "original background refill did not finish under its captured owner");
            if (!req_ren || req_pending || req_accept !== 1'b1)
                $fatal(1, "waiting load was not accepted as soon as lookup resumed");

            if (expect_kind == 0) begin
                if (!op_complete || busy ||
                    res_rdata !== backing_word({younger_addr[31:2], 2'b00}))
                    $fatal(1, "younger cache hit did not accept and complete in one cycle");
                accepted_transactions = accepted_transactions + 1;
                completed_transactions = completed_transactions + 1;
                @(posedge clk);
                #1;
                req_ren = 1'b0;
            end else if (expect_kind == 1) begin
                if (op_complete || !busy || !dut.victim_restore)
                    $fatal(1, "victim load was not accepted through the restore path");
                accepted_transactions = accepted_transactions + 1;
                @(posedge clk);
                #1;
                req_pending = 1'b1;
                req_ren = 1'b0;
                @(negedge clk);
                if (!op_complete || early_complete ||
                    res_rdata !== backing_word({younger_addr[31:2], 2'b00}))
                    $fatal(1, "victim load did not complete with restored data");
                completed_transactions = completed_transactions + 1;
                @(posedge clk);
                #1;
                req_pending = 1'b0;
            end else begin
                if (op_complete || !busy)
                    $fatal(1, "uncached younger load did not remain incomplete at acceptance");
                run_second_miss(younger_addr);
            end

            if (accepted_transactions != completed_transactions)
                $fatal(1, "younger interlock lost a processor transaction");
            if (expect_kind == 2 && read_count != reads_before + 8)
                $fatal(1, "younger miss backing-read count was incorrect");
            if (expect_kind != 2 && read_count != reads_before + 4)
                $fatal(1, "cache/victim hit issued an unexpected backing refill");
            $display("PASS: case %0d waits=%0d accepted=%0d completed=%0d reads=%0d",
                     which, wait_cycles, accepted_transactions,
                     completed_transactions, read_count - reads_before);
        end
    endtask

    integer i;
    initial begin
        run_interlock_case(0, 32'h00001000, 2'd0, 32'h00001000, 0, 0, 0);
        run_interlock_case(1, 32'h00001000, 2'd2, 32'h00001000, 0, 0, 0);
        run_interlock_case(2, 32'h00001020, 2'd0, 32'h0000102C, 0, 0, 0);
        run_interlock_case(3, 32'h00000700, 2'd0, 32'h00000500, 0, 1, 0);
        run_interlock_case(4, 32'h00000700, 2'd0, 32'h00000510, 0, 4, 0);
        run_interlock_case(5, 32'h00000510, 2'd0, 32'h00000500, 1, 3, 0);
        run_interlock_case(6, 32'h00001000, 2'd0, 32'h00001200, 2, 0, 0);
        run_interlock_case(7, 32'h00001000, 2'd0, 32'h00001010, 2, 0, 1);
        $display("PASS: all younger-load interlock cases");
        $finish;
    end

    initial begin
        #200000;
        $fatal(1, "younger-load interlock test timed out");
    end
endmodule
