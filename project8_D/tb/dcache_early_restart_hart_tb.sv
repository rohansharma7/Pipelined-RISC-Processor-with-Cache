`timescale 1ns/1ps

module dcache_early_restart_hart_tb #(
    parameter [0:0] ENABLE = 1'b1
);
    reg clk = 1'b0;
    always #5 clk = ~clk;

    reg rst = 1'b1;
    wire imem_ready, imem_valid, imem_ren;
    wire [31:0] imem_addr, imem_rdata;
    wire dmem_ready, dmem_valid, dmem_ren, dmem_wen;
    wire [31:0] dmem_addr, dmem_wdata, dmem_rdata;
    wire [3:0] dmem_mask;
    wire retired, retire_trap, retire_halt;
    wire [31:0] retire_pc, retire_npc, retire_inst, retire_wdata;
    wire [4:0] retire_rd;

    memory #(.SIZE(1024), .LATENCY(4), .INTERVAL(2)) imem (
        .i_clk(clk), .i_rst(rst), .o_ready(imem_ready),
        .i_addr(imem_addr), .i_ren(imem_ren), .i_wen(1'b0),
        .i_mask(4'hf), .i_wdata(32'd0), .o_valid(imem_valid),
        .o_rdata(imem_rdata)
    );

    memory #(.SIZE(1024), .LATENCY(4), .INTERVAL(2)) dmem (
        .i_clk(clk), .i_rst(rst), .o_ready(dmem_ready),
        .i_addr(dmem_addr), .i_ren(dmem_ren), .i_wen(dmem_wen),
        .i_mask(dmem_mask), .i_wdata(dmem_wdata),
        .o_valid(dmem_valid), .o_rdata(dmem_rdata)
    );

    hart #(
        .EARLY_RESTART_ENABLE(1'b0),
        .DCACHE_EARLY_RESTART_ENABLE(ENABLE)
    ) dut (
        .i_clk(clk), .i_rst(rst),
        .i_imem_ready(imem_ready), .o_imem_raddr(imem_addr),
        .o_imem_ren(imem_ren), .i_imem_valid(imem_valid),
        .i_imem_rdata(imem_rdata),
        .i_dmem_ready(dmem_ready), .o_dmem_addr(dmem_addr),
        .o_dmem_ren(dmem_ren), .o_dmem_wen(dmem_wen),
        .o_dmem_wdata(dmem_wdata), .o_dmem_mask(dmem_mask),
        .i_dmem_valid(dmem_valid), .i_dmem_rdata(dmem_rdata),
        .o_retire_valid(retired), .o_retire_trap(retire_trap),
        .o_retire_halt(retire_halt), .o_retire_pc(retire_pc),
        .o_retire_next_pc(retire_npc), .o_retire_inst(retire_inst),
        .o_retire_rd_waddr(retire_rd), .o_retire_rd_wdata(retire_wdata)
    );

    function automatic [31:0] load_instruction(
        input [2:0] funct3,
        input [11:0] immediate
    );
        load_instruction = {immediate, 5'd1, funct3, 5'd2, 7'h03};
    endfunction

    function automatic [31:0] raw_word(input [1:0] word_id);
        case (word_id)
            2'd0: raw_word = 32'h80FF7F01;
            2'd1: raw_word = 32'h12345678;
            2'd2: raw_word = 32'h80FF7F01;
            default: raw_word = 32'h89ABCDEF;
        endcase
    endfunction

    reg [31:0] program_words [0:11];
    integer case_index = -1;
    integer cycles;
    integer accepts;
    integer completions;
    integer early_completions;
    integer refill_reads;
    integer refill_responses;
    integer retire_count;
    integer accept_cycle;
    integer completion_cycle;
    integer case_done = 0;
    reg case_active = 1'b0;
    reg [2:0] case_funct3;
    reg [11:0] case_immediate;
    reg [31:0] case_expected;

    always @(posedge clk) begin
        if (rst) begin
            cycles = 0;
            accepts = 0;
            completions = 0;
            early_completions = 0;
            refill_reads = 0;
            refill_responses = 0;
            retire_count = 0;
            accept_cycle = -1;
            completion_cycle = -1;
        end else if (case_active) begin
            cycles = cycles + 1;
            if (dut.dcache_req_accept) begin
                accepts = accepts + 1;
                accept_cycle = cycles;
                if (accepts != 1)
                    $fatal(1, "processor load was accepted more than once");
            end
            if (dmem_ren && dmem_ready)
                refill_reads = refill_reads + 1;
            if (dmem_valid)
                refill_responses = refill_responses + 1;

            if (dut.i_dcache.o_early_complete) begin
                early_completions = early_completions + 1;
                if (dmem_valid !== 1'b1 || dut.dmem_sent !== 1'b1 ||
                    dut.dcache_op_complete !== 1'b1 || dut.mem_stall !== 1'b0 ||
                    dut.i_dcache.o_busy !== 1'b1 ||
                    dut.i_dcache.word_k !== ((case_immediate >> 2) & 2'b11) ||
                    dut.i_dcache.refill_word !== ((case_immediate >> 2) & 2'b11) ||
                    dut.dcache_rdata !== dmem_rdata ||
                    dut.loaded_data_mem !== case_expected)
                    $fatal(1, "early response was not the requested extended word");
                $display("EARLY_PRE case=%0d cycle=%0d pc=%h valid=%b addr=%h word=%0d present=%b accept=%b pending=%b state=%0d req_count=%0d resp_count=%0d mem_valid=%b mem_data=%h dcache_data=%h extended=%h complete=%b stall=%b wb_valid=%b wb_data=%h",
                         case_index, cycles, dut.pc_mem, dut.valid_mem, dut.dmem_addr,
                         dut.i_dcache.refill_word, dut.dcache_req_present,
                         dut.dcache_req_accept, dut.dmem_sent,
                         dut.i_dcache.curr_state, dut.i_dcache.send_word,
                         dut.i_dcache.word_k, dmem_valid, dmem_rdata,
                         dut.dcache_rdata, dut.loaded_data_mem, dut.dcache_op_complete,
                         dut.mem_stall, dut.valid_wb, dut.loaded_data_wb);
                if (early_completions != 1)
                    $fatal(1, "load completed early more than once");
            end

            if (dut.dcache_op_complete) begin
                completions = completions + 1;
                completion_cycle = cycles;
                if (dut.loaded_data_mem !== case_expected || accepts != 1)
                    $fatal(1, "load completion did not own the accepted data");
            end

            if (retired) begin
                if (retire_trap)
                    $fatal(1, "unexpected trap at PC %h", retire_pc);
                retire_count = retire_count + 1;
                if (retire_pc !== ((retire_count - 1) * 4))
                    $fatal(1, "retirement order changed at instruction %0d", retire_count);
                $display("RETIRE case=%0d pc=%h rd=%0d value=%h halt=%b",
                         case_index, retire_pc, retire_rd, retire_wdata, retire_halt);
                case (retire_pc)
                    32'h00000000: begin
                        if (retire_rd !== 5'd1)
                            $fatal(1, "base-address instruction retired incorrectly");
                    end
                    32'h00000004: begin
                        if (retire_rd !== 5'd2 || retire_wdata !== case_expected)
                            $fatal(1, "load retired incorrect destination or value");
                    end
                    32'h00000008: begin
                        if (retire_rd !== 5'd3 || retire_wdata !== case_expected)
                            $fatal(1, "dependent ALU instruction did not consume the load");
                    end
                    32'h0000002C: begin
                        if (!retire_halt || retire_count != 12)
                            $fatal(1, "program did not retire exactly once through halt");
                        if (accepts != 1 || completions != 1 ||
                            early_completions != ENABLE ||
                            refill_reads != 4 || refill_responses != 4)
                            $fatal(1, "transaction/refill counts were incorrect: accept=%0d complete=%0d early=%0d reads=%0d responses=%0d",
                                   accepts, completions, early_completions,
                                   refill_reads, refill_responses);
                        if (dut.i_dcache.curr_state !== 2'd0 || dut.i_dcache.o_busy)
                            $fatal(1, "program ended before its refill completed");
                        if (!(dut.i_dcache.valid0[5'd16] &&
                              dut.i_dcache.tags0[5'd16] == 23'd0) &&
                            !(dut.i_dcache.valid1[5'd16] &&
                              dut.i_dcache.tags1[5'd16] == 23'd0))
                            $fatal(1, "completed line was not installed");
                        $display("PASS: case %0d funct3=%b imm=%0d expected=%h latency=%0d cycles=%0d",
                                 case_index, case_funct3, case_immediate,
                                 case_expected, completion_cycle - accept_cycle, cycles);
                        case_done = 1;
                    end
                    default: begin
                        if (retire_count > 12)
                            $fatal(1, "instruction retired more than once");
                    end
                endcase
            end
        end
    end

    always @(posedge clk) begin
        if (!rst && case_active && dut.i_dcache.o_early_complete) begin
            #1;
            if (!dut.valid_wb || dut.loaded_data_wb !== case_expected ||
                dut.inst_wb[6:0] !== 7'h03)
                $fatal(1, "MEM/WB failed to capture the early load on its completion edge");
            $display("EARLY_POST case=%0d cycle=%0d wb_valid=%b wb_load=%h wb_inst=%h refill_state=%0d",
                     case_index, cycles, dut.valid_wb, dut.loaded_data_wb,
                     dut.inst_wb, dut.i_dcache.curr_state);
        end
    end

    task automatic run_case(
        input integer index,
        input [2:0] funct3,
        input [11:0] immediate,
        input [31:0] expected
    );
        integer word_id;
        integer set_id;
        integer word_in_line;
        begin
            case_index = index;
            case_funct3 = funct3;
            case_immediate = immediate;
            case_expected = expected;
            case_done = 0;
            case_active = 1'b0;
            @(negedge clk);
            rst = 1'b1;
            repeat (3) @(posedge clk);
            @(negedge clk);
            rst = 1'b0;

            program_words[0] = 32'h10000093;
            program_words[1] = load_instruction(funct3, immediate);
            program_words[2] = 32'h000101B3;
            for (word_id = 3; word_id < 11; word_id = word_id + 1)
                program_words[word_id] = 32'h00000013;
            program_words[11] = 32'h00100073;

            for (word_id = 0; word_id < 12; word_id = word_id + 1) begin
                set_id = (word_id * 4) >> 4;
                word_in_line = word_id & 3;
                dut.i_icache.valid0[set_id] = 1'b1;
                dut.i_icache.tags0[set_id] = 23'd0;
                dut.i_icache.datas0[set_id][word_in_line] = program_words[word_id];
            end
            case_active = 1'b1;
            wait(case_done);
            case_active = 1'b0;
            @(negedge clk);
        end
    endtask

    integer byte_index;
    initial begin
        for (byte_index = 0; byte_index < 1024; byte_index = byte_index + 1) begin
            imem.mem[byte_index] = 8'd0;
            dmem.mem[byte_index] = 8'd0;
        end
        dmem.mem['h100] = 8'h01; dmem.mem['h101] = 8'h7F;
        dmem.mem['h102] = 8'hFF; dmem.mem['h103] = 8'h80;
        dmem.mem['h104] = 8'h78; dmem.mem['h105] = 8'h56;
        dmem.mem['h106] = 8'h34; dmem.mem['h107] = 8'h12;
        dmem.mem['h108] = 8'h01; dmem.mem['h109] = 8'h7F;
        dmem.mem['h10A] = 8'hFF; dmem.mem['h10B] = 8'h80;
        dmem.mem['h10C] = 8'hEF; dmem.mem['h10D] = 8'hCD;
        dmem.mem['h10E] = 8'hAB; dmem.mem['h10F] = 8'h89;

        run_case(0, 3'b010, 12'd0, 32'h80FF7F01);
        run_case(1, 3'b010, 12'd4, 32'h12345678);
        run_case(2, 3'b010, 12'd8, 32'h80FF7F01);
        run_case(3, 3'b010, 12'd12, 32'h89ABCDEF);
        run_case(4, 3'b000, 12'd0, 32'h00000001);
        run_case(5, 3'b000, 12'd3, 32'hFFFFFF80);
        run_case(6, 3'b100, 12'd1, 32'h0000007F);
        run_case(7, 3'b100, 12'd10, 32'h000000FF);
        run_case(8, 3'b001, 12'd0, 32'h00007F01);
        run_case(9, 3'b001, 12'd10, 32'hFFFF80FF);
        run_case(10, 3'b101, 12'd6, 32'h00001234);
        run_case(11, 3'b101, 12'd8, 32'h00007F01);
        if (ENABLE)
            $display("PASS: enabled hart load early-restart suite");
        else
            $display("PASS: disabled hart architectural comparison suite");
        $finish;
    end

    initial begin
        #200000;
        $fatal(1, "hart early-restart test timed out");
    end
endmodule
