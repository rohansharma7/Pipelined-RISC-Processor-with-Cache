`timescale 1ns/1ps

module dcache_refill_ownership_tb;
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
    wire req_accept, op_complete;
    wire [31:0] mem_wdata, res_rdata;
    reg [31:0] ext_input = 32'd0;
    reg [3:0] ext_mask = 4'hf;
    reg [2:0] ext_funct3 = 3'b010;
    wire [31:0] ext_result;

    dcache dut (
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
        .i_req_addr(req_addr),
        .i_req_ren(req_ren),
        .i_req_wen(req_wen),
        .i_req_mask(req_mask),
        .i_req_wdata(req_wdata),
        .o_res_rdata(res_rdata)
    );

    data_loader i_extender (
        .read_data(ext_input),
        .mask(ext_mask),
        .funct3(ext_funct3),
        .loaded_data(ext_result)
    );

    function automatic [31:0] refill_data(
        input [27:0] line_id,
        input [1:0] word_id
    );
        begin
            refill_data = 32'hA5000000 ^ {line_id[23:0], 4'b0000} ^
                          {28'd0, word_id, 2'b00};
        end
    endfunction

    task automatic reset_cache;
        begin
            @(negedge clk);
            rst = 1'b1;
            req_ren = 1'b0;
            req_wen = 1'b0;
            req_pending = 1'b0;
            mem_ready = 1'b0;
            mem_valid = 1'b0;
            @(posedge clk);
            #1;
            if (dut.curr_state !== 2'd0)
                $fatal(1, "reset did not return FSM to LOOKUP");
            @(negedge clk);
            rst = 1'b0;
        end
    endtask

    task automatic begin_load_miss(
        input [31:0] address,
        input change_live_address
    );
        reg [27:0] line_id;
        begin
            line_id = address[31:4];
            @(negedge clk);
            req_addr = address;
            req_ren = 1'b1;
            req_wen = 1'b0;
            mem_ready = 1'b0;
            mem_valid = 1'b0;
            #1;
            if (busy !== 1'b1)
                $fatal(1, "load miss did not assert busy");
            if (req_accept !== 1'b1 || op_complete !== 1'b0)
                $fatal(1, "load miss acceptance/completion handshake is incorrect");
            @(posedge clk);
            #1;
            req_pending = 1'b1;
            if (dut.curr_state !== 2'd1 || dut.refill_line !== line_id)
                $fatal(1, "load miss failed to capture refill line");
            if (dut.victim_r !== dut.victim_set)
                $fatal(1, "load miss failed to capture replacement way");
            selected_way_for_test = dut.victim_r;
            @(negedge clk);
            req_ren = 1'b0;
            if (change_live_address)
                req_addr = 32'hDEADBEEC;
            #1;
            if (busy !== 1'b1)
                $fatal(1, "blocking load miss released before refill completion");
        end
    endtask

    task automatic begin_store_miss(input [31:0] address, input [31:0] data);
        reg [27:0] line_id;
        begin
            line_id = address[31:4];
            @(negedge clk);
            req_addr = address;
            req_ren = 1'b0;
            req_wen = 1'b1;
            req_mask = 4'hf;
            req_wdata = data;
            mem_ready = 1'b0;
            mem_valid = 1'b0;
            #1;
            if (busy !== 1'b1)
                $fatal(1, "store miss did not assert busy");
            if (req_accept !== 1'b1 || op_complete !== 1'b0)
                $fatal(1, "store miss acceptance/completion handshake is incorrect");
            @(posedge clk);
            #1;
            req_pending = 1'b1;
            if (dut.curr_state !== 2'd1 || dut.refill_line !== line_id)
                $fatal(1, "store miss failed to capture refill line");
            if (dut.victim_r !== dut.victim_set)
                $fatal(1, "store miss failed to capture replacement way");
            selected_way_for_test = dut.victim_r;
            @(negedge clk);
            req_wen = 1'b0;
        end
    endtask

    task automatic check_word_written(
        input [1:0] word_id,
        input [31:0] expected_data
    );
        begin
            if (selected_way_for_test) begin
                if (dut.datas1[dut.refill_set][word_id] !== expected_data)
                    $fatal(1, "word %0d was not written to captured way 1", word_id);
            end else begin
                if (dut.datas0[dut.refill_set][word_id] !== expected_data)
                    $fatal(1, "word %0d was not written to captured way 0", word_id);
            end
        end
    endtask

    task automatic check_line_not_installed(input [27:0] line_id);
        begin
            if (dut.valid0[line_id[4:0]] &&
                dut.tags0[line_id[4:0]] == line_id[27:5])
                $fatal(1, "new line became valid before all words arrived");
            if (dut.valid1[line_id[4:0]] &&
                dut.tags1[line_id[4:0]] == line_id[27:5])
                $fatal(1, "new line became valid in way 1 before refill completed");
        end
    endtask

    task automatic service_refill(input [27:0] expected_line, input is_store);
        integer word_id;
        reg [31:0] expected_addr;
        reg [31:0] response_data;
        begin
            if (dut.refill_line !== expected_line)
                $fatal(1, "refill owner changed before service");
            if (dut.victim_r !== selected_way_for_test)
                $fatal(1, "replacement way changed during active refill");
            if (dut.refill_set !== expected_line[4:0] ||
                dut.refill_tag !== expected_line[27:5])
                $fatal(1, "derived refill set/tag do not match captured line");

            for (word_id = 0; word_id < 4; word_id = word_id + 1) begin
                expected_addr = {expected_line, word_id[1:0], 2'b00};
                response_data = refill_data(expected_line, word_id[1:0]);

                @(negedge clk);
                mem_ready = 1'b0;
                mem_valid = 1'b0;
                #1;
                if (mem_ren !== 1'b0)
                    $fatal(1, "memory request asserted while backpressured");
                if (mem_addr !== expected_addr)
                    $fatal(1, "backpressured request address did not retain refill owner");
                if (dut.send_word !== word_id[1:0])
                    $fatal(1, "request counter advanced without memory acceptance");
                if (req_accept !== 1'b0 || op_complete !== 1'b0)
                    $fatal(1, "active refill reaccepted or prematurely completed its processor request");

                @(negedge clk);
                mem_ready = 1'b1;
                #1;
                if (mem_ren !== 1'b1 || mem_addr !== expected_addr)
                    $fatal(1, "accepted read did not use captured line and word order");
                @(posedge clk);
                #1;

                @(negedge clk);
                mem_ready = 1'b0;
                mem_valid = 1'b1;
                mem_rdata = response_data;
                if (dut.word_k !== word_id[1:0])
                    $fatal(1, "response counter is out of sequential order");
                @(posedge clk);
                #1;
                check_word_written(word_id[1:0], response_data);
                if (word_id < 3)
                    check_line_not_installed(expected_line);

                @(negedge clk);
                mem_valid = 1'b0;
            end

            if (dut.valid0[expected_line[4:0]] &&
                dut.tags0[expected_line[4:0]] == expected_line[27:5])
                begin end
            else if (dut.valid1[expected_line[4:0]] &&
                     dut.tags1[expected_line[4:0]] == expected_line[27:5])
                begin end
            else
                $fatal(1, "complete refill did not install valid tag");
            if (is_store) begin
                if (op_complete !== 1'b0)
                    $fatal(1, "store miss completed before FIFO enqueue");
            end else begin
                if (op_complete !== 1'b1)
                    $fatal(1, "load miss did not complete after full line installation");
                @(posedge clk);
                #1;
                req_pending = 1'b0;
            end
        end
    endtask

    task automatic check_evicted_line(
        input [27:0] expected_line
    );
        reg [127:0] expected_data;
        begin
            expected_data = {
                refill_data(expected_line, 2'd3),
                refill_data(expected_line, 2'd2),
                refill_data(expected_line, 2'd1),
                refill_data(expected_line, 2'd0)
            };
            if (!dut.i_victim.valid ||
                dut.i_victim.line_addr !== expected_line ||
                dut.i_victim.line_data !== expected_data)
                $fatal(1, "victim insertion did not preserve displaced line");
        end
    endtask

    integer offset;
    reg [31:0] store_address;
    reg [31:0] store_value;
    reg [27:0] line_a, line_b, line_c;
    reg selected_way_for_test;
    integer accepted_writes;
    reg transaction_outstanding = 1'b0;
    reg refill_monitor_active = 1'b0;
    reg [27:0] refill_monitor_line = 28'd0;
    reg [1:0] refill_monitor_word = 2'd0;

    always @(posedge clk) begin
        if (rst) begin
            refill_monitor_active = 1'b0;
            refill_monitor_line = 28'd0;
            refill_monitor_word = 2'd0;
        end else begin
            if (dut.start_refill) begin
                if (refill_monitor_active)
                    $fatal(1, "new refill started before the active refill completed");
                refill_monitor_active = 1'b1;
                refill_monitor_line = req_addr[31:4];
                refill_monitor_word = 2'd0;
            end
            if (mem_ren &&
                (mem_addr[31:4] !== refill_monitor_line ||
                 mem_addr[3:2] !== dut.send_word))
                $fatal(1, "accepted refill read used the wrong refill identity");
            if (dut.refill_valid) begin
                if (!refill_monitor_active ||
                    dut.refill_line !== refill_monitor_line ||
                    dut.word_k !== refill_monitor_word)
                    $fatal(1, "refill response did not match active ordered refill");
                if (refill_monitor_word == 2'd3)
                    refill_monitor_active = 1'b0;
                else
                    refill_monitor_word = refill_monitor_word + 2'd1;
            end
            if (dut.early_load_complete &&
                (!refill_monitor_active ||
                 dut.refill_line !== refill_monitor_line))
                $fatal(1, "early load response did not match active refill identity");
        end
    end

    always @(posedge clk) begin
        if (rst) begin
            transaction_outstanding <= 1'b0;
        end else begin
            if (req_accept && transaction_outstanding)
                $fatal(1, "processor request was accepted twice");
            if (op_complete && !(transaction_outstanding || req_accept))
                $fatal(1, "processor operation completed without acceptance");
            if (op_complete)
                transaction_outstanding <= 1'b0;
            else if (req_accept)
                transaction_outstanding <= 1'b1;
        end
    end

    initial begin
        req_mask = 4'hf;
        accepted_writes = 0;
        reset_cache();

        for (offset = 0; offset < 4; offset = offset + 1) begin
            reset_cache();
            begin_load_miss(32'h00001000 + (offset * 4), 1'b1);
            service_refill((32'h00001000 + (offset * 4)) >> 4, 1'b0);
            if (busy !== 1'b0)
                $fatal(1, "load miss remained busy after complete line install");
        end
        $display("PASS: load misses at all offsets and live-address independence");

        reset_cache();
        begin_load_miss(32'h00001008, 1'b0);
        service_refill(32'h00001000 >> 4, 1'b0);
        @(negedge clk);
        req_addr = 32'h00001008;
        req_ren = 1'b1;
        for (offset = 0; offset < 2; offset = offset + 1) begin
            #1;
            if (req_accept !== 1'b1 || op_complete !== 1'b1 || busy !== 1'b0)
                $fatal(1, "load hit did not accept and complete in the same cycle");
            @(posedge clk);
            #1;
            if (offset == 0) begin
                @(negedge clk);
            end
        end
        @(negedge clk);
        req_ren = 1'b0;
        $display("PASS: same-cycle load-hit completion and back-to-back load hits");

        @(negedge clk);
        req_addr = 32'h00001008;
        req_wdata = 32'h1234ABCD;
        req_mask = 4'hf;
        req_wen = 1'b1;
        #1;
        if (req_accept !== 1'b1 || op_complete !== 1'b1 ||
            dut.store_ok !== 1'b1)
            $fatal(1, "store hit with FIFO room did not accept, enqueue, and complete");
        @(posedge clk);
        #1;
        if (dut.buf_count !== 3'd1)
            $fatal(1, "store hit did not enqueue exactly once");
        @(negedge clk);
        req_wen = 1'b0;
        mem_ready = 1'b1;
        @(posedge clk);
        #1;
        mem_ready = 1'b0;
        if (dut.buf_count !== 3'd0)
            $fatal(1, "store-hit write-through did not drain");
        $display("PASS: same-cycle store-hit completion");

        @(negedge clk);
        req_addr = 32'h00001008;
        req_wen = 1'b1;
        req_wdata = 32'h11110001;
        mem_ready = 1'b0;
        @(posedge clk);
        #1;
        @(negedge clk);
        req_wdata = 32'h22220002;
        mem_ready = 1'b1;
        #1;
        if (dut.store_ok !== 1'b1 || dut.buf_send !== 1'b1 ||
            req_accept !== 1'b1 || op_complete !== 1'b1)
            $fatal(1, "simultaneous enqueue/dequeue was not recognized");
        @(posedge clk);
        #1;
        if (dut.buf_count !== 3'd1)
            $fatal(1, "simultaneous enqueue/dequeue changed FIFO occupancy");
        @(negedge clk);
        req_wen = 1'b0;
        @(posedge clk);
        #1;
        if (dut.buf_count !== 3'd0)
            $fatal(1, "simultaneous enqueue/dequeue left unexpected FIFO data");
        mem_ready = 1'b0;

        for (offset = 0; offset < 4; offset = offset + 1) begin
            @(negedge clk);
            req_addr = 32'h00001008;
            req_wen = 1'b1;
            req_wdata = 32'h33000000 | offset;
            #1;
            if (req_accept !== 1'b1 || op_complete !== 1'b1 ||
                dut.store_ok !== 1'b1)
                $fatal(1, "store hit failed while filling write-through FIFO");
            @(posedge clk);
            #1;
        end
        if (dut.buf_count !== 3'd4)
            $fatal(1, "failed to fill the four-entry store FIFO");

        @(negedge clk);
        req_wen = 1'b0;
        @(negedge clk);
        req_addr = 32'h00001008;
        req_wen = 1'b1;
        req_wdata = 32'h44000005;
        #1;
        if (req_accept !== 1'b1 || op_complete !== 1'b0 || busy !== 1'b1)
            $fatal(1, "full-FIFO store was not accepted and held incomplete");
        @(posedge clk);
        #1;
        req_pending = 1'b1;
        @(negedge clk);
        req_wen = 1'b0;
        mem_ready = 1'b1;
        #1;
        if (dut.buf_send !== 1'b1 || dut.store_ok !== 1'b1)
            $fatal(1, "full-FIFO store did not enqueue with simultaneous dequeue");
        @(posedge clk);
        #1;
        if (dut.buf_count !== 3'd4 || op_complete !== 1'b1)
            $fatal(1, "full-FIFO store completion did not preserve FIFO occupancy");
        @(negedge clk);
        mem_ready = 1'b0;
        @(posedge clk);
        #1;
        req_pending = 1'b0;
        mem_ready = 1'b1;
        repeat (4) begin
            @(posedge clk);
            #1;
        end
        if (dut.buf_count !== 3'd0)
            $fatal(1, "store FIFO failed to drain after backpressure");
        mem_ready = 1'b0;
        $display("PASS: full-FIFO backpressure and simultaneous enqueue/dequeue");

        @(negedge clk);
        req_addr = 32'h00001008;
        req_ren = 1'b1;
        #1;
        if (req_accept !== 1'b1 || op_complete !== 1'b1)
            $fatal(1, "load after stores did not complete as a hit");
        @(posedge clk);
        #1;
        @(negedge clk);
        req_ren = 1'b0;
        $display("PASS: store-to-load ordering");

        ext_input = 32'h80FF7F01;
        ext_mask = 4'b1000;
        ext_funct3 = 3'b000;
        #1;
        if (ext_result !== 32'hFFFFFF80)
            $fatal(1, "LB sign extension failed");
        ext_funct3 = 3'b100;
        #1;
        if (ext_result !== 32'h00000080)
            $fatal(1, "LBU zero extension failed");
        ext_mask = 4'b1100;
        ext_funct3 = 3'b001;
        #1;
        if (ext_result !== 32'hFFFF80FF)
            $fatal(1, "LH sign extension failed");
        ext_funct3 = 3'b101;
        #1;
        if (ext_result !== 32'h000080FF)
            $fatal(1, "LHU zero extension failed");
        $display("PASS: signed and unsigned byte/halfword data extension");

        for (offset = 0; offset < 4; offset = offset + 1) begin
            reset_cache();
            store_address = 32'h00002000 + (offset * 4);
            store_value = 32'h5A000000 | offset;
            begin_store_miss(store_address, store_value);
            service_refill(store_address[31:4], 1'b1);

            @(posedge clk);
            #1;
            if (dut.buf_count !== 3'd1)
                $fatal(1, "store miss did not enqueue exactly one write");
            if (op_complete !== 1'b1)
                $fatal(1, "store miss did not complete after FIFO enqueue");
            @(posedge clk);
            #1;
            req_pending = 1'b0;
            if (dut.store_buf_addr[dut.buf_head] !== store_address ||
                dut.store_buf_data[dut.buf_head] !== store_value)
                $fatal(1, "store FIFO captured wrong address or data");
            if (selected_way_for_test) begin
                if (dut.datas1[dut.refill_set][store_address[3:2]] !== store_value)
                    $fatal(1, "store merge did not update captured line way 1");
            end else if (dut.datas0[dut.refill_set][store_address[3:2]] !== store_value)
                $fatal(1, "store merge did not update captured line way 0");

            @(negedge clk);
            mem_ready = 1'b1;
            #1;
            if (mem_wen !== 1'b1 || mem_addr !== store_address ||
                mem_wdata !== store_value)
                $fatal(1, "store FIFO did not present the expected backing write");
            @(posedge clk);
            accepted_writes = accepted_writes + mem_wen;
            #1;
            if (dut.buf_count !== 3'd0)
                $fatal(1, "accepted backing write did not dequeue");
            mem_ready = 1'b0;
        end
        if (accepted_writes != 4)
            $fatal(1, "expected four backing writes, observed %0d", accepted_writes);
        $display("PASS: store misses at all offsets and write-through behavior");

        reset_cache();
        line_a = 28'h0000010;
        line_b = 28'h0000030;
        line_c = 28'h0000050;
        begin_load_miss({line_a, 4'b0000}, 1'b0);
        service_refill(line_a, 1'b0);
        begin_load_miss({line_b, 4'b0000}, 1'b0);
        service_refill(line_b, 1'b0);
        begin_load_miss({line_c, 4'b0000}, 1'b0);
        check_evicted_line(line_a);
        service_refill(line_c, 1'b0);
        @(negedge clk);
        req_addr = {line_a, 4'b0000};
        req_ren = 1'b1;
        #1;
        if (req_accept !== 1'b1 || op_complete !== 1'b0 ||
            dut.victim_restore !== 1'b1)
            $fatal(1, "victim load was not accepted as a blocking restore");
        @(posedge clk);
        #1;
        req_pending = 1'b1;
        @(negedge clk);
        req_ren = 1'b0;
        #1;
        if (op_complete !== 1'b1 ||
            res_rdata !== refill_data(line_a, 2'd0))
            $fatal(1, "victim load did not complete with restored data");
        @(posedge clk);
        #1;
        req_pending = 1'b0;
        $display("PASS: victim insertion preserves displaced line and data");

        reset_cache();
        begin_load_miss({line_a, 4'b0000}, 1'b0);
        service_refill(line_a, 1'b0);
        begin_load_miss({line_b, 4'b0000}, 1'b0);
        service_refill(line_b, 1'b0);
        begin_load_miss({line_c, 4'b0000}, 1'b0);
        service_refill(line_c, 1'b0);
        @(negedge clk);
        req_addr = {line_a, 4'b0100};
        req_wen = 1'b1;
        req_wdata = 32'hC001CAFE;
        req_mask = 4'hf;
        #1;
        if (req_accept !== 1'b1 || op_complete !== 1'b0 ||
            dut.victim_restore !== 1'b1)
            $fatal(1, "victim store was not accepted as a blocking restore");
        @(posedge clk);
        #1;
        req_pending = 1'b1;
        @(negedge clk);
        req_wen = 1'b0;
        @(posedge clk);
        #1;
        if (op_complete !== 1'b1 || dut.buf_count !== 3'd1 ||
            dut.store_buf_addr[dut.buf_head] !== {line_a, 4'b0100} ||
            dut.store_buf_data[dut.buf_head] !== 32'hC001CAFE)
            $fatal(1, "victim store did not enqueue and complete exactly once");
        @(posedge clk);
        #1;
        req_pending = 1'b0;
        mem_ready = 1'b1;
        @(posedge clk);
        #1;
        mem_ready = 1'b0;
        $display("PASS: victim-cache store restoration and completion");

        reset_cache();
        begin_load_miss(32'h00003008, 1'b1);
        begin
            reg [27:0] reset_line;
            reset_line = 32'h00003008 >> 4;
            @(negedge clk);
            mem_ready = 1'b1;
            #1;
            if (mem_ren !== 1'b1)
                $fatal(1, "reset test failed to issue first refill request");
            @(posedge clk);
            #1;
            @(negedge clk);
            mem_ready = 1'b0;
            mem_valid = 1'b1;
            mem_rdata = refill_data(reset_line, 2'd0);
            @(posedge clk);
            #1;
            @(negedge clk);
            mem_valid = 1'b0;
            rst = 1'b1;
            @(posedge clk);
            #1;
            if (dut.curr_state !== 2'd0 || dut.refill_line !== 28'd0 ||
                dut.victim_r !== 1'b0 || dut.word_k !== 2'd0 ||
                dut.send_word !== 2'd0 || dut.valid0 !== 32'd0 ||
                dut.valid1 !== 32'd0)
                $fatal(1, "reset did not clear active refill state");
            @(negedge clk);
            rst = 1'b0;
            if (mem_ren !== 1'b0)
                $fatal(1, "refill request remained active after reset");
        end
        $display("PASS: reset clears active refill ownership");

        $display("PASS: all D-cache refill ownership directed tests");
        $finish;
    end

    initial begin
        #50000;
        $fatal(1, "D-cache transaction test timed out");
    end
endmodule
