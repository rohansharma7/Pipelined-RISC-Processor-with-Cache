`timescale 1ns/1ps

module dcache_younger_store_tb;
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
    integer cycle_count = 0;
    integer read_count = 0;
    integer write_count = 0;
    integer total_write_count = 0;
    integer case_id = -1;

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

    function automatic [31:0] backing_word(input [31:0] address);
        backing_word = 32'hC0DE0000 ^ address;
    endfunction

    function automatic [31:0] merge_word(
        input [31:0] old_word,
        input [31:0] data,
        input [3:0] mask
    );
        reg [31:0] byte_mask;
        begin
            byte_mask = {{8{mask[3]}}, {8{mask[2]}},
                         {8{mask[1]}}, {8{mask[0]}}};
            merge_word = (old_word & ~byte_mask) | (data & byte_mask);
        end
    endfunction

    always @(posedge clk) begin
        if (rst) begin
            cycle_count = 0;
            read_count = 0;
            write_count = 0;
        end else begin
            cycle_count = cycle_count + 1;
            if (mem_ren && mem_ready)
                read_count = read_count + 1;
            if (mem_wen && mem_ready)
                write_count = write_count + 1;
            if (mem_wen && mem_ready)
                total_write_count = total_write_count + 1;
        end
    end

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
            if (dut.curr_state !== 2'd0 || dut.buf_count !== 3'd0)
                $fatal(1, "reset failed to clear D-cache transaction state");
            @(negedge clk);
            rst = 1'b0;
        end
    endtask

    task automatic start_load(input [31:0] address);
        begin
            @(negedge clk);
            req_addr = address;
            req_ren = 1'b1;
            req_wen = 1'b0;
            #1;
            if (!req_accept || op_complete || !busy)
                $fatal(1, "load miss acceptance/completion was incorrect");
            @(posedge clk);
            #1;
            req_pending = 1'b1;
            @(negedge clk);
            req_ren = 1'b0;
            if (dut.curr_state !== 2'd1 ||
                dut.refill_line !== address[31:4] ||
                dut.refill_word !== address[3:2])
                $fatal(1, "load miss did not capture line and word offset");
        end
    endtask

    task automatic issue_refill_reads(input [27:0] line_id);
        integer word_id;
        begin
            for (word_id = 0; word_id < 4; word_id = word_id + 1) begin
                mem_ready = 1'b0;
                repeat (2) @(negedge clk);
                mem_ready = 1'b1;
                #1;
                if (!mem_ren || mem_addr !== {line_id, word_id[1:0], 2'b00})
                    $fatal(1, "refill request lost captured identity under backpressure");
                @(posedge clk);
                #1;
                mem_ready = 1'b0;
                @(negedge clk);
            end
            if (dut.curr_state !== 2'd2)
                $fatal(1, "refill did not wait for all four responses");
        end
    endtask

    task automatic return_refill_words(
        input [27:0] line_id,
        input integer requested_word,
        input bit store_arrives_on_final,
        input [31:0] store_address,
        input [3:0] store_mask,
        input [31:0] store_data
    );
        integer word_id;
        reg [31:0] mru_snapshot;
        reg victim_valid_snapshot;
        reg [27:0] victim_line_snapshot;
        reg [127:0] victim_data_snapshot;
        begin
            for (word_id = 0; word_id < 4; word_id = word_id + 1) begin
                @(negedge clk);
                if (!req_wen) begin
                    if (!store_arrives_on_final && word_id > requested_word) begin
                        req_addr = store_address;
                        req_wen = 1'b1;
                        req_mask = store_mask;
                        req_wdata = store_data;
                    end
                    if (store_arrives_on_final && word_id == 3) begin
                        req_addr = store_address;
                        req_wen = 1'b1;
                        req_mask = store_mask;
                        req_wdata = store_data;
                    end
                end

                mem_valid = 1'b1;
                mem_rdata = backing_word({line_id, word_id[1:0], 2'b00});
                #1;
                if (dut.word_k !== word_id[1:0])
                    $fatal(1, "refill response counter lost word ordering");
                if (word_id == requested_word) begin
                    if (!early_complete || !op_complete || !req_pending ||
                        res_rdata !== mem_rdata)
                        $fatal(1, "original load did not complete on its requested response");
                end else if (early_complete) begin
                    $fatal(1, "original load completed more than once");
                end

                if (req_wen) begin
                    if (req_accept || op_complete || early_complete ||
                        dut.store_ok || dut.start_miss || dut.victim_restore)
                        $fatal(1, "unaccepted younger store caused acceptance or a side effect");
                    if (dut.mru !== mru_snapshot ||
                        dut.i_victim.valid !== victim_valid_snapshot ||
                        (victim_valid_snapshot &&
                         (dut.i_victim.line_addr !== victim_line_snapshot ||
                          dut.i_victim.line_data !== victim_data_snapshot)))
                        $fatal(1, "waiting store changed replacement or victim ownership");
                    $display("S_WAIT_PRE case=%0d cycle=%0d addr=%08x mask=%b data=%08x accept=%b sent=%b complete=%b refill=%0d line=%07x req=%0d resp=%0d",
                             case_id, cycle_count, req_addr, req_mask, req_wdata,
                             req_accept, req_pending, op_complete, dut.curr_state,
                             dut.refill_line, dut.send_word, dut.word_k);
                end

                @(posedge clk);
                #1;
                if (word_id == requested_word)
                    req_pending = 1'b0;
                mem_valid = 1'b0;
                if (word_id == requested_word) begin
                    mru_snapshot = dut.mru;
                    victim_valid_snapshot = dut.i_victim.valid;
                    victim_line_snapshot = dut.i_victim.line_addr;
                    victim_data_snapshot = dut.i_victim.line_data;
                end
                if (req_wen)
                    $display("S_WAIT_POST case=%0d cycle=%0d addr=%08x accept=%b pending=%b complete=%b refill=%0d line=%07x dcache_busy=%b",
                             case_id, cycle_count, req_addr, req_accept, req_pending,
                             op_complete, dut.curr_state, dut.refill_line, busy);
            end
        end
    endtask

    task automatic prefill_line(input [31:0] address);
        integer word_id;
        reg [27:0] line_id;
        begin
            line_id = address[31:4];
            start_load(address);
            issue_refill_reads(line_id);
            for (word_id = 0; word_id < 4; word_id = word_id + 1) begin
                @(negedge clk);
                mem_valid = 1'b1;
                mem_rdata = backing_word({line_id, word_id[1:0], 2'b00});
                #1;
                if (word_id == address[3:2]) begin
                    if (!early_complete || !op_complete)
                        $fatal(1, "prefill load did not complete early");
                end else if (early_complete || op_complete) begin
                    $fatal(1, "prefill load completed on the wrong response");
                end
                @(posedge clk);
                #1;
                if (word_id == address[3:2])
                    req_pending = 1'b0;
                mem_valid = 1'b0;
            end
            if (dut.curr_state !== 2'd0)
                $fatal(1, "prefill refill did not complete");
        end
    endtask

    task automatic finish_store(
        input integer expected_kind,
        input [31:0] store_address,
        input [3:0] store_mask,
        input [31:0] store_data
    );
        integer word_id;
        reg [27:0] line_id;
        reg [31:0] expected_word;
        integer target_read_start;
        begin
            expected_word = merge_word(
                backing_word({store_address[31:2], 2'b00}),
                store_data, store_mask);
            target_read_start = read_count;
            #1;
            if (!req_wen || !req_accept || req_pending)
                $fatal(1, "waiting store was not accepted immediately when lookup resumed");

            if (expected_kind == 0) begin
                if (!op_complete || !dut.store_ok || busy)
                    $fatal(1, "store hit did not accept, enqueue and complete together");
                @(posedge clk);
                #1;
                @(negedge clk);
                req_wen = 1'b0;
            end else if (expected_kind == 1) begin
                if (op_complete || !dut.victim_restore || !busy)
                    $fatal(1, "victim store did not take the restore path");
                @(posedge clk);
                #1;
                req_pending = 1'b1;
                @(negedge clk);
                req_wen = 1'b0;
                #1;
                if (dut.curr_state !== 2'd3 || !dut.store_ok)
                    $fatal(1, "victim store did not proceed to write-through enqueue");
                @(posedge clk);
                #1;
                if (dut.buf_count !== 3'd1)
                    $fatal(1, "victim store was not enqueued exactly once");
                @(negedge clk);
                if (!op_complete || req_accept)
                    $fatal(1, "victim store did not complete after enqueue");
                @(posedge clk);
                #1;
                req_pending = 1'b0;
            end else begin
                if (op_complete || !busy || !dut.start_refill)
                    $fatal(1, "uncached store did not start its own refill");
                @(posedge clk);
                #1;
                req_pending = 1'b1;
                req_wen = 1'b0;
                line_id = store_address[31:4];
                if (dut.refill_line !== line_id || !dut.write_r)
                    $fatal(1, "uncached store did not own its refill");
                issue_refill_reads(line_id);
                for (word_id = 0; word_id < 4; word_id = word_id + 1) begin
                    @(negedge clk);
                    mem_valid = 1'b1;
                    mem_rdata = backing_word({line_id, word_id[1:0], 2'b00});
                    #1;
                    if (op_complete || early_complete)
                        $fatal(1, "store miss completed on a refill response");
                    @(posedge clk);
                    #1;
                    mem_valid = 1'b0;
                end
                @(negedge clk);
                if (dut.curr_state !== 2'd3 || !dut.store_ok)
                    $fatal(1, "store refill did not enqueue in write-through state");
                @(posedge clk);
                #1;
                if (dut.buf_count !== 3'd1)
                    $fatal(1, "store refill was not enqueued exactly once");
                @(negedge clk);
                if (!op_complete || req_accept)
                    $fatal(1, "store miss did not complete after FIFO enqueue");
                @(posedge clk);
                #1;
                req_pending = 1'b0;
            end

            if (dut.buf_count !== 3'd1 ||
                dut.store_buf_addr[dut.buf_head] !== {store_address[31:2], 2'b00} ||
                dut.store_buf_data[dut.buf_head] !== expected_word)
                $fatal(1, "store FIFO address or masked data was incorrect");
            if (expected_kind == 2 && read_count != target_read_start + 4)
                $fatal(1, "uncached younger store did not issue exactly four reads");
            @(negedge clk);
            mem_ready = 1'b1;
            #1;
            if (!mem_wen || mem_addr !== {store_address[31:2], 2'b00} ||
                mem_wdata !== expected_word)
                $fatal(1, "backing write did not preserve the accepted store");
            @(posedge clk);
            #1;
            if (dut.buf_count !== 3'd0)
                $fatal(1, "accepted backing write did not dequeue the store");
            mem_ready = 1'b0;
            if (req_pending || dut.curr_state !== 2'd0)
                $fatal(1, "store or refill ownership remained active after completion");
            if (write_count != 1)
                $fatal(1, "expected one backing write in case %0d, got %0d",
                       case_id, write_count);
        end
    endtask

    task automatic run_case(
        input integer which,
        input [31:0] original_address,
        input integer requested_word,
        input [31:0] store_address,
        input [3:0] store_mask,
        input integer expected_kind,
        input integer prefill_kind,
        input bit store_arrives_on_final
    );
        reg [27:0] original_line;
        begin
            case_id = which;
            reset_cache();
            if (prefill_kind == 1)
                prefill_line(32'h00000100);
            else if (prefill_kind == 2) begin
                prefill_line(32'h00000100);
                prefill_line(32'h00000300);
            end else if (prefill_kind == 3)
                prefill_line(32'h00000110);

            original_line = original_address[31:4];
            start_load(original_address);
            issue_refill_reads(original_line);
            return_refill_words(
                original_line, requested_word, store_arrives_on_final,
                store_address, store_mask, 32'h1234ABCD);
            if (dut.curr_state !== 2'd0)
                $fatal(1, "original load refill did not complete independently");
            finish_store(expected_kind, store_address, store_mask, 32'h1234ABCD);
            $display("PASS: younger-store case %0d reads=%0d writes=%0d",
                     which, read_count, write_count);
        end
    endtask

    task automatic reset_while_store_waits;
        reg [27:0] line_id;
        begin
            case_id = 8;
            reset_cache();
            line_id = 32'h00000900 >> 4;
            start_load(32'h00000900);
            issue_refill_reads(line_id);
            @(negedge clk);
            mem_valid = 1'b1;
            mem_rdata = backing_word(32'h00000900);
            #1;
            if (!early_complete || !op_complete)
                $fatal(1, "reset test failed to complete the original load early");
            @(posedge clk);
            #1;
            req_pending = 1'b0;
            mem_valid = 1'b0;
            @(negedge clk);
            req_addr = 32'h00000904;
            req_wen = 1'b1;
            req_mask = 4'hf;
            req_wdata = 32'h87654321;
            #1;
            if (req_accept || op_complete || dut.store_ok ||
                dut.curr_state == 2'd0 || dut.buf_count != 3'd0)
                $fatal(1, "reset test did not reach an unaccepted waiting store");
            @(posedge clk);
            #1;
            if (req_accept || op_complete || dut.store_ok ||
                req_pending || dut.buf_count != 3'd0)
                $fatal(1, "waiting store was accepted before reset");
            @(negedge clk);
            rst = 1'b1;
            req_wen = 1'b0;
            @(posedge clk);
            #1;
            if (dut.curr_state !== 2'd0 ||
                dut.buf_count !== 3'd0 || dut.early_done ||
                req_accept || op_complete || mem_wen)
                $fatal(1, "reset failed to cancel active refill and unaccepted store");
            @(negedge clk);
            rst = 1'b0;
            #1;
            if (req_accept || op_complete || mem_wen)
                $fatal(1, "cancelled store reappeared after reset");
            $display("PASS: reset cancels an unaccepted younger store");
        end
    endtask

    initial begin
        run_case(0, 32'h00000504, 1, 32'h00000504, 4'hf, 0, 0, 0);
        run_case(1, 32'h00000504, 1, 32'h00000500, 4'h1, 0, 0, 0);
        run_case(2, 32'h00000504, 1, 32'h0000050c, 4'h3, 0, 0, 0);
        run_case(3, 32'h00000304, 1, 32'h00000100, 4'h8, 0, 1, 0);
        run_case(4, 32'h00000504, 1, 32'h00000110, 4'hc, 0, 3, 0);
        run_case(5, 32'h00000504, 1, 32'h00000100, 4'h2, 1, 2, 0);
        run_case(6, 32'h00000504, 1, 32'h00000700, 4'h4, 2, 0, 0);
        run_case(7, 32'h00000504, 1, 32'h00000710, 4'hf, 2, 0, 1);
        reset_while_store_waits();
        if (total_write_count != 8)
            $fatal(1, "expected eight accepted backing writes, got %0d",
                   total_write_count);
        $display("PASS: all younger-store interlock cases");
        $finish;
    end

    initial begin
        #500000;
        $fatal(1, "younger-store interlock test timed out");
    end
endmodule
