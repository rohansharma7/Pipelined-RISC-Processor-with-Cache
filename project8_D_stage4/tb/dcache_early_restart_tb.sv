`timescale 1ns/1ps

module dcache_early_restart_tb;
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
    wire [31:0] extended_data;
    integer cycles = 0;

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

    data_loader extender (
        .read_data(res_rdata),
        .mask(req_mask),
        .funct3(3'b010),
        .loaded_data(extended_data)
    );

    always @(posedge clk)
        if (!rst)
            cycles <= cycles + 1;
        else
            cycles <= 0;

    function automatic [31:0] response_word(input [27:0] line_id, input [1:0] word_id);
        response_word = 32'hC3000000 ^ {line_id[23:0], 4'b0000} ^
                        {28'd0, word_id, 2'b00};
    endfunction

    task automatic reset_dut;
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
                dut.word_k !== 2'd0 || dut.send_word !== 2'd0)
                $fatal(1, "reset failed to clear active early-refill state");
            @(negedge clk);
            rst = 1'b0;
        end
    endtask

    task automatic accept_load(input [31:0] address);
        begin
            @(negedge clk);
            req_addr = address;
            req_ren = 1'b1;
            req_wen = 1'b0;
            mem_ready = 1'b0;
            mem_valid = 1'b0;
            #1;
            if (!req_accept || op_complete || !busy)
                $fatal(1, "backing load miss handshake was incorrect");
            @(posedge clk);
            #1;
            req_pending = 1'b1;
            @(negedge clk);
            req_ren = 1'b0;
            if (dut.refill_line !== address[31:4] ||
                dut.refill_word !== address[3:2])
                $fatal(1, "refill did not capture line and requested word");
        end
    endtask

    task automatic issue_all_reads(input [27:0] line_id);
        integer word_id;
        begin
            repeat (2) begin
                mem_ready = 1'b0;
                #1;
                if (mem_ren || mem_addr[31:4] !== line_id || dut.send_word !== 2'd0)
                    $fatal(1, "memory backpressure changed refill ownership");
                @(posedge clk);
                @(negedge clk);
            end
            for (word_id = 0; word_id < 4; word_id = word_id + 1) begin
                mem_ready = 1'b1;
                mem_valid = 1'b0;
                #1;
                if (!mem_ren || mem_addr !== {line_id, word_id[1:0], 2'b00})
                    $fatal(1, "refill read did not use captured line and order");
                @(posedge clk);
                #1;
                @(negedge clk);
            end
            mem_ready = 1'b0;
            repeat (3) begin
                if (op_complete || early_complete)
                    $fatal(1, "load completed without its requested response word");
                @(posedge clk);
                @(negedge clk);
            end
        end
    endtask

    task automatic check_installed(input [27:0] line_id);
        begin
            if (dut.valid0[line_id[4:0]] &&
                dut.tags0[line_id[4:0]] == line_id[27:5]) begin
                if (dut.datas0[line_id[4:0]][0] !== response_word(line_id, 2'd0) ||
                    dut.datas0[line_id[4:0]][1] !== response_word(line_id, 2'd1) ||
                    dut.datas0[line_id[4:0]][2] !== response_word(line_id, 2'd2) ||
                    dut.datas0[line_id[4:0]][3] !== response_word(line_id, 2'd3))
                    $fatal(1, "installed refill data was incorrect in way 0");
            end else if (dut.valid1[line_id[4:0]] &&
                         dut.tags1[line_id[4:0]] == line_id[27:5]) begin
                if (dut.datas1[line_id[4:0]][0] !== response_word(line_id, 2'd0) ||
                    dut.datas1[line_id[4:0]][1] !== response_word(line_id, 2'd1) ||
                    dut.datas1[line_id[4:0]][2] !== response_word(line_id, 2'd2) ||
                    dut.datas1[line_id[4:0]][3] !== response_word(line_id, 2'd3))
                    $fatal(1, "installed refill data was incorrect in way 1");
            end else begin
                $fatal(1, "refill did not install a valid tag");
            end
        end
    endtask

    task automatic complete_load_refill(input [31:0] address);
        integer word_id;
        reg [27:0] line_id;
        begin
            line_id = address[31:4];
            accept_load(address);
            issue_all_reads(line_id);
            for (word_id = 0; word_id < 4; word_id = word_id + 1) begin
                mem_valid = 1'b1;
                mem_rdata = response_word(line_id, word_id[1:0]);
                #1;
                if (dut.word_k !== word_id[1:0])
                    $fatal(1, "refill response counter lost sequential ordering");
                if (word_id[1:0] == address[3:2]) begin
                    if (!early_complete || !op_complete || res_rdata !== mem_rdata ||
                        extended_data !== mem_rdata || !busy)
                        $fatal(1, "same-edge early response did not select the incoming word");
                end else if (early_complete || op_complete) begin
                    $fatal(1, "load completed on a non-requested refill response");
                end
                @(posedge clk);
                #1;
                if (word_id[1:0] == address[3:2]) begin
                    if (dut.early_done !== 1'b1)
                        $fatal(1, "early completion was not recorded exactly once");
                end
                if (word_id < 3)
                    check_installed_partial(line_id);
                @(negedge clk);
                mem_valid = 1'b0;
            end
            if (op_complete)
                $fatal(1, "background refill completed the original load a second time");
            req_pending = 1'b0;
            check_installed(line_id);
            if (dut.curr_state !== 2'd0 || busy)
                $fatal(1, "refill did not finish after all four responses");
        end
    endtask

    task automatic check_installed_partial(input [27:0] line_id);
        begin
            if ((dut.valid0[line_id[4:0]] &&
                 dut.tags0[line_id[4:0]] == line_id[27:5]) ||
                (dut.valid1[line_id[4:0]] &&
                 dut.tags1[line_id[4:0]] == line_id[27:5]))
                $fatal(1, "partial refill was exposed as a valid complete line");
        end
    endtask

    integer offset;
    reg [27:0] victim_a, victim_b, victim_c;
    initial begin
        reset_dut();

        for (offset = 0; offset < 4; offset = offset + 1) begin
            reset_dut();
            complete_load_refill(32'h00001000 + offset * 4);
            if (dut.refill_word !== offset[1:0])
                $fatal(1, "captured request word offset changed");
            $display("PASS: load offset %0d response at cycle %0d", offset, cycles);
        end
        $display("PASS: incoming-word bypass, one completion, four ordered reads, and full install");

        reset_dut();
        accept_load(32'h00002008);
        issue_all_reads(28'h0000200);
        for (offset = 0; offset < 3; offset = offset + 1) begin
            mem_valid = 1'b1;
            mem_rdata = response_word(28'h0000200, offset[1:0]);
            #1;
            if (offset == 2) begin
                if (!early_complete || !op_complete || res_rdata !== mem_rdata)
                    $fatal(1, "active-refill guard test failed to complete the original load");
            end else if (early_complete || op_complete) begin
                $fatal(1, "non-requested response completed the load");
            end
            @(posedge clk);
            #1;
            mem_valid = 1'b0;
            if (offset == 2)
                req_pending = 1'b0;
            @(negedge clk);
        end
        req_addr = 32'h00003004;
        req_ren = 1'b1;
        #1;
        if (req_accept || op_complete || dut.refill_line !== 28'h0000200)
            $fatal(1, "younger request was accepted after early completion during refill");
        mem_valid = 1'b1;
        mem_rdata = response_word(28'h0000200, 2'd3);
        #1;
        if (req_accept || op_complete || early_complete)
            $fatal(1, "final refill response incorrectly completed the younger request");
        @(posedge clk);
        #1;
        mem_valid = 1'b0;
        req_ren = 1'b0;
        check_installed(28'h0000200);
        rst = 1'b1;
        @(posedge clk);
        #1;
        if (dut.early_done || dut.curr_state !== 2'd0)
            $fatal(1, "reset did not cancel the active refill");
        @(negedge clk);
        rst = 1'b0;
        $display("PASS: active-refill guard and reset");

        reset_dut();
        begin : store_miss_test
            integer word_id;
            reg [27:0] store_line;
            store_line = 28'h0000400;
            @(negedge clk);
            req_addr = {store_line, 4'b1000};
            req_wen = 1'b1;
            req_ren = 1'b0;
            req_wdata = 32'h1234ABCD;
            req_mask = 4'hf;
            #1;
            if (!req_accept || op_complete)
                $fatal(1, "store miss acceptance was incorrect");
            @(posedge clk);
            #1;
            req_pending = 1'b1;
            @(negedge clk);
            req_wen = 1'b0;
            if (dut.refill_word !== 2'd2)
                $fatal(1, "store miss did not capture requested word");
            for (word_id = 0; word_id < 4; word_id = word_id + 1) begin
                mem_ready = 1'b1;
                #1;
                if (!mem_ren)
                    $fatal(1, "store refill read was not issued");
                @(posedge clk);
                #1;
                @(negedge clk);
            end
            mem_ready = 1'b0;
            repeat (2) @(posedge clk);
            for (word_id = 0; word_id < 4; word_id = word_id + 1) begin
                mem_valid = 1'b1;
                mem_rdata = response_word(store_line, word_id[1:0]);
                #1;
                if (early_complete || op_complete)
                    $fatal(1, "store miss completed before FIFO enqueue");
                @(posedge clk);
                #1;
                @(negedge clk);
                mem_valid = 1'b0;
            end
            #1;
            if (early_complete || op_complete || !dut.store_ok || dut.buf_count != 0)
                $fatal(1, "store miss did not present its FIFO enqueue after refill");
            @(posedge clk);
            #1;
            if (dut.buf_count != 1 || !op_complete)
                $fatal(1, "store miss did not complete after exactly one FIFO enqueue");
            req_pending = 1'b0;
        end
        $display("PASS: store misses do not use early completion");

        reset_dut();
        victim_a = 28'h0000050;
        victim_b = 28'h0000070;
        victim_c = 28'h0000090;
        complete_load_refill({victim_a, 4'b0000});
        complete_load_refill({victim_b, 4'b0000});
        complete_load_refill({victim_c, 4'b0000});
        if (!dut.i_victim.valid || dut.i_victim.line_addr !== {victim_a[27:5], victim_a[4:0]})
            $fatal(1, "enabled refill changed victim-cache insertion");
        @(negedge clk);
        req_addr = {victim_a, 4'b0100};
        req_ren = 1'b1;
        #1;
        if (!req_accept || op_complete || early_complete || !dut.victim_restore)
            $fatal(1, "victim restore was changed by early restart");
        @(posedge clk);
        #1;
        req_pending = 1'b1;
        @(negedge clk);
        req_ren = 1'b0;
        #1;
        if (!op_complete || early_complete ||
            res_rdata !== response_word(victim_a, 2'd1))
            $fatal(1, "victim restore did not complete with its original data");
        @(posedge clk);
        #1;
        req_pending = 1'b0;
        $display("PASS: victim-cache restoration remains blocking and correct");

        $display("PASS: all D-cache early-restart directed tests");
        $finish;
    end

    initial begin
        #100000;
        $fatal(1, "D-cache early-restart test timed out");
    end
endmodule
