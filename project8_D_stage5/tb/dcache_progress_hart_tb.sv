`timescale 1ns/1ps

module dcache_progress_hart_tb #(
    parameter [0:0] ENABLE = 1'b0,
    parameter integer LAT = 4,
    parameter integer II = 2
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

    memory #(.SIZE(1024), .LATENCY(LAT), .INTERVAL(II)) imem (
        .i_clk(clk), .i_rst(rst), .o_ready(imem_ready),
        .i_addr(imem_addr), .i_ren(imem_ren), .i_wen(1'b0),
        .i_mask(4'hf), .i_wdata(32'd0), .o_valid(imem_valid),
        .o_rdata(imem_rdata)
    );

    memory #(.SIZE(1024), .LATENCY(LAT), .INTERVAL(II)) dmem (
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

    function automatic [31:0] encode_i(
        input [11:0] immediate, input [4:0] rs1, input [2:0] funct3,
        input [4:0] rd, input [6:0] opcode
    );
        encode_i = {immediate, rs1, funct3, rd, opcode};
    endfunction

    function automatic [31:0] encode_r(
        input [6:0] funct7, input [4:0] rs2, input [4:0] rs1,
        input [2:0] funct3, input [4:0] rd
    );
        encode_r = {funct7, rs2, rs1, funct3, rd, 7'h33};
    endfunction

    function automatic [31:0] encode_b(
        input [2:0] funct3, input [4:0] rs1, input [4:0] rs2,
        input integer byte_offset
    );
        reg [12:0] immediate;
        begin
            immediate = byte_offset[12:0];
            encode_b = {immediate[12], immediate[10:5], rs2, rs1, funct3,
                        immediate[4:1], immediate[11], 7'h63};
        end
    endfunction

    function automatic [31:0] encode_j(
        input [4:0] rd, input integer byte_offset
    );
        reg [20:0] immediate;
        begin
            immediate = byte_offset[20:0];
            encode_j = {immediate[20], immediate[10:1], immediate[11],
                        immediate[19:12], rd, 7'h6F};
        end
    endfunction

    function automatic [31:0] refill_word(input [1:0] word_id);
        case (word_id)
            2'd0: refill_word = 32'h80FF7F01;
            2'd1: refill_word = 32'h12345678;
            2'd2: refill_word = 32'h80FF7F01;
            default: refill_word = 32'h89ABCDEF;
        endcase
    endfunction

    function automatic [7:0] initial_byte(input integer byte_id);
        case (byte_id)
             0: initial_byte = 8'h01;
             1: initial_byte = 8'h7F;
             2: initial_byte = 8'hFF;
             3: initial_byte = 8'h80;
             4: initial_byte = 8'h78;
             5: initial_byte = 8'h56;
             6: initial_byte = 8'h34;
             7: initial_byte = 8'h12;
             8: initial_byte = 8'h01;
             9: initial_byte = 8'h7F;
            10: initial_byte = 8'hFF;
            11: initial_byte = 8'h80;
            12: initial_byte = 8'hEF;
            13: initial_byte = 8'hCD;
            14: initial_byte = 8'hAB;
            default: initial_byte = 8'h89;
        endcase
    endfunction

    reg [31:0] program_words [0:63];
    integer workload;
    integer word_offset;
    integer program_length;
    integer execution_cycles;
    integer monitored_cycles;
    integer acceptance_count;
    integer completion_count;
    integer early_completion_count;
    integer refill_read_count;
    integer refill_response_count;
    integer backing_write_count;
    integer retired_count;
    integer early_cycle;
    integer accept_cycle;
    integer completion_cycle;
    integer background_cycles;
    integer exmem_advances;
    integer memwb_advances;
    integer original_load_retired_in_refill;
    integer younger_retired_in_refill;
    integer branch_resolutions_in_refill;
    integer redirects_in_refill;
    integer exposed_ifetch_stalls;
    integer load_use_stalls;
    integer mem_stall_cycles;
    integer case_halted;
    reg case_active;
    reg early_seen;
    integer set_id;
    integer word_in_line;
    integer byte_index;
    integer expected_retired_count;
    reg [31:0] loaded_word;
    wire refill_active = (dut.i_dcache.curr_state == 2'd1) ||
                         (dut.i_dcache.curr_state == 2'd2);
    wire background_cycle = refill_active &&
                            (early_seen ||
                             (dut.dcache_early_complete && !dut.i_dcache.fill_done));

    task automatic emit(input [31:0] instruction);
        begin
            program_words[program_length] = instruction;
            program_length = program_length + 1;
        end
    endtask

    task automatic build_program(input integer which);
        integer k;
        begin
            program_length = 0;
            emit(encode_i(12'h100, 5'd0, 3'b000, 5'd1, 7'h13));
            emit(encode_i(word_offset * 4, 5'd1, 3'b010, 5'd2, 7'h03));
            case (which)
                0: begin
                    emit(encode_i(12'd1, 5'd0, 3'b000, 5'd3, 7'h13));
                    emit(encode_i(12'd2, 5'd0, 3'b000, 5'd4, 7'h13));
                    emit(encode_i(12'd3, 5'd0, 3'b000, 5'd5, 7'h13));
                    emit(encode_i(12'd4, 5'd0, 3'b000, 5'd6, 7'h13));
                end
                1: begin
                    emit(encode_i(12'd9, 5'd0, 3'b000, 5'd3, 7'h13));
                    emit(encode_i(12'd3, 5'd0, 3'b000, 5'd4, 7'h13));
                    emit(encode_r(7'd0, 5'd4, 5'd3, 3'b000, 5'd5));
                    emit(encode_r(7'd0, 5'd4, 5'd3, 3'b111, 5'd6));
                    emit(encode_r(7'd0, 5'd4, 5'd3, 3'b110, 5'd7));
                    emit(encode_r(7'd0, 5'd4, 5'd3, 3'b100, 5'd8));
                end
                2: begin
                    emit(encode_i(12'd1, 5'd2, 3'b000, 5'd3, 7'h13));
                end
                3: begin
                    emit(encode_i(12'd1, 5'd2, 3'b000, 5'd3, 7'h13));
                    emit(encode_i(12'd1, 5'd3, 3'b000, 5'd4, 7'h13));
                    emit(encode_r(7'd0, 5'd3, 5'd4, 3'b000, 5'd5));
                    emit(encode_r(7'd0, 5'd2, 5'd5, 3'b100, 5'd6));
                    emit(encode_i(12'h0FF, 5'd6, 3'b111, 5'd7, 7'h13));
                end
                4: begin
                    emit(encode_b(3'b000, 5'd2, 5'd2, 8));
                    emit(encode_i(12'd99, 5'd0, 3'b000, 5'd10, 7'h13));
                    emit(encode_i(12'd11, 5'd0, 3'b000, 5'd3, 7'h13));
                end
                5: begin
                    emit(encode_i(12'd1, 5'd0, 3'b000, 5'd3, 7'h13));
                    emit(encode_i(12'd1, 5'd0, 3'b000, 5'd4, 7'h13));
                    emit(encode_b(3'b000, 5'd3, 5'd4, 8));
                    emit(encode_i(12'd99, 5'd0, 3'b000, 5'd10, 7'h13));
                    emit(encode_i(12'd2, 5'd0, 3'b000, 5'd5, 7'h13));
                end
                6: begin
                    emit(encode_i(12'd1, 5'd0, 3'b000, 5'd3, 7'h13));
                    emit(encode_i(12'd2, 5'd0, 3'b000, 5'd4, 7'h13));
                    emit(encode_b(3'b000, 5'd3, 5'd4, 8));
                    emit(encode_i(12'd3, 5'd0, 3'b000, 5'd6, 7'h13));
                    emit(encode_i(12'd4, 5'd0, 3'b000, 5'd7, 7'h13));
                end
                7: begin
                    emit(encode_j(5'd5, 8));
                    emit(encode_i(12'd99, 5'd0, 3'b000, 5'd10, 7'h13));
                    emit(encode_i(12'd7, 5'd0, 3'b000, 5'd3, 7'h13));
                end
                8: begin
                    emit(encode_b(3'b000, 5'd0, 5'd0, 8));
                    emit(encode_i(12'd99, 5'd0, 3'b000, 5'd10, 7'h13));
                    emit(encode_i(12'd13, 5'd0, 3'b000, 5'd3, 7'h13));
                end
                default: begin
                    for (k = 0; k < 12; k = k + 1)
                        emit(encode_i(k + 1, 5'd0, 3'b000, k + 3, 7'h13));
                end
            endcase
            emit(32'h00100073);
        end
    endtask

    task automatic check_final_state;
        integer k;
        begin
            loaded_word = refill_word(word_offset[1:0]);
            if (dut.i_rf.register_file[1] !== 32'h00000100 ||
                dut.i_rf.register_file[2] !== loaded_word)
                $fatal(1, "base or load result is incorrect in case %0d/%0d", workload, word_offset);

            case (workload)
                0: begin
                    if (dut.i_rf.register_file[3] !== 1 ||
                        dut.i_rf.register_file[4] !== 2 ||
                        dut.i_rf.register_file[5] !== 3 ||
                        dut.i_rf.register_file[6] !== 4)
                        $fatal(1, "independent ADDI result mismatch");
                    expected_retired_count = 7;
                end
                1: begin
                    if (dut.i_rf.register_file[5] !== 12 ||
                        dut.i_rf.register_file[6] !== 1 ||
                        dut.i_rf.register_file[7] !== 11 ||
                        dut.i_rf.register_file[8] !== 10)
                        $fatal(1, "independent arithmetic/logical result mismatch");
                    expected_retired_count = 9;
                end
                2: begin
                    if (dut.i_rf.register_file[3] !== loaded_word + 32'd1)
                        $fatal(1, "immediately dependent ALU result mismatch");
                    expected_retired_count = 4;
                end
                3: begin
                    if (dut.i_rf.register_file[3] !== loaded_word + 32'd1 ||
                        dut.i_rf.register_file[4] !== loaded_word + 32'd2 ||
                        dut.i_rf.register_file[5] !== (loaded_word * 2 + 3) ||
                        dut.i_rf.register_file[6] !== ((loaded_word * 2 + 3) ^ loaded_word) ||
                        dut.i_rf.register_file[7] !== (((loaded_word * 2 + 3) ^ loaded_word) & 32'hFF))
                        $fatal(1, "dependent ALU chain result mismatch");
                    expected_retired_count = 8;
                end
                4: begin
                    if (dut.i_rf.register_file[3] !== 11 ||
                        dut.i_rf.register_file[10] !== 0)
                        $fatal(1, "dependent taken branch or wrong-path result mismatch");
                    expected_retired_count = 5;
                end
                5: begin
                    if (dut.i_rf.register_file[3] !== 1 ||
                        dut.i_rf.register_file[4] !== 1 ||
                        dut.i_rf.register_file[5] !== 2 ||
                        dut.i_rf.register_file[10] !== 0)
                        $fatal(1, "independent taken branch result mismatch");
                    expected_retired_count = 7;
                end
                6: begin
                    if (dut.i_rf.register_file[3] !== 1 ||
                        dut.i_rf.register_file[4] !== 2 ||
                        dut.i_rf.register_file[6] !== 3 ||
                        dut.i_rf.register_file[7] !== 4)
                        $fatal(1, "independent not-taken branch result mismatch");
                    expected_retired_count = 8;
                end
                7: begin
                    if (dut.i_rf.register_file[3] !== 7 ||
                        dut.i_rf.register_file[5] !== 12 ||
                        dut.i_rf.register_file[10] !== 0)
                        $fatal(1, "jump link or correct-path result mismatch");
                    expected_retired_count = 5;
                end
                8: begin
                    if (dut.i_rf.register_file[3] !== 13 ||
                        dut.i_rf.register_file[10] !== 0)
                        $fatal(1, "mispredicted branch or wrong-path result mismatch");
                    expected_retired_count = 5;
                end
                default: begin
                    for (k = 0; k < 12; k = k + 1)
                        if (dut.i_rf.register_file[k + 3] !== k + 1)
                            $fatal(1, "long non-memory sequence result mismatch");
                    expected_retired_count = 15;
                end
            endcase

            if (retired_count !== expected_retired_count)
                $fatal(1, "retired instruction count %0d != expected %0d in case %0d",
                       retired_count, expected_retired_count, workload);
            if ((workload == 2 || workload == 3 || workload == 4) &&
                load_use_stalls == 0)
                $fatal(1, "dependent workload did not exercise a load-use stall");
            if ((workload == 4 || workload == 5 || workload == 7 || workload == 8) &&
                redirects_in_refill == 0 && word_offset < 3 && ENABLE)
                $fatal(1, "taken control-flow instruction did not redirect during refill");
            if (workload == 6 && redirects_in_refill != 0)
                $fatal(1, "not-taken branch incorrectly redirected during refill");
            if (workload == 8 && word_offset < 3 && ENABLE &&
                branch_resolutions_in_refill == 0)
                $fatal(1, "branch was not resolved while refill remained active");
            if (acceptance_count != 1 || completion_count != 1 ||
                early_completion_count != ENABLE || refill_read_count != 4 ||
                refill_response_count != 4 || backing_write_count != 0)
                $fatal(1, "transaction counts incorrect in case %0d/%0d", workload, word_offset);
        end
    endtask

    integer task_word;
    integer arch_reg;
    task automatic run_case(input integer which, input integer requested_word);
        integer selected_way;
        begin
            workload = which;
            word_offset = requested_word;
            case_active = 1'b0;
            @(negedge clk);
            rst = 1'b1;
            repeat (3) @(posedge clk);
            @(negedge clk);
            rst = 1'b0;

            for (task_word = 0; task_word < 64; task_word = task_word + 1)
                program_words[task_word] = 32'h00000013;
            build_program(which);
            for (task_word = 0; task_word < 64; task_word = task_word + 1) begin
                set_id = task_word >> 2;
                word_in_line = task_word & 3;
                dut.i_icache.valid0[set_id] = 1'b1;
                dut.i_icache.tags0[set_id] = 23'd0;
                dut.i_icache.datas0[set_id][word_in_line] = program_words[task_word];
            end

            case_active = 1'b1;
            $display("CASE %0d %0d", workload, word_offset);
            wait(case_halted);
            execution_cycles = monitored_cycles;
            wait(dut.i_dcache.curr_state == 2'd0 &&
                 dut.i_dcache.refill_assert_active == 1'b0);
            @(negedge clk);

            if (!(dut.i_dcache.valid0[5'd16] &&
                  dut.i_dcache.tags0[5'd16] == 23'd0))
                if (!(dut.i_dcache.valid1[5'd16] &&
                      dut.i_dcache.tags1[5'd16] == 23'd0))
                    $fatal(1, "captured line was not installed in case %0d", workload);
            if (dut.i_dcache.valid0[5'd16] &&
                dut.i_dcache.tags0[5'd16] == 23'd0)
                selected_way = 0;
            else
                selected_way = 1;
            if ((selected_way == 0 &&
                 (dut.i_dcache.datas0[5'd16][0] !== 32'h80FF7F01 ||
                  dut.i_dcache.datas0[5'd16][1] !== 32'h12345678 ||
                  dut.i_dcache.datas0[5'd16][2] !== 32'h80FF7F01 ||
                  dut.i_dcache.datas0[5'd16][3] !== 32'h89ABCDEF)) ||
                (selected_way == 1 &&
                 (dut.i_dcache.datas1[5'd16][0] !== 32'h80FF7F01 ||
                  dut.i_dcache.datas1[5'd16][1] !== 32'h12345678 ||
                  dut.i_dcache.datas1[5'd16][2] !== 32'h80FF7F01 ||
                  dut.i_dcache.datas1[5'd16][3] !== 32'h89ABCDEF)))
                $fatal(1, "refill words were not installed in the captured way");

            check_final_state();
            for (byte_index = 0; byte_index < 16; byte_index = byte_index + 1)
                if (dmem.mem['h100 + byte_index] !==
                    initial_byte(byte_index))
                    $fatal(1, "backing-memory byte %0d changed unexpectedly", byte_index);
            if (refill_read_count != 4 || refill_response_count != 4)
                $fatal(1, "background refill did not complete all four words");

            $write("ARCH %0d %0d", workload, word_offset);
            for (arch_reg = 1; arch_reg < 32; arch_reg = arch_reg + 1)
                $write(" %08x", dut.i_rf.register_file[arch_reg]);
            $display("");
            $display("FILL %0d %0d %0d %08x %08x %08x %08x %08x",
                     workload, word_offset, selected_way,
                     dut.i_dcache.refill_line,
                     selected_way ? dut.i_dcache.datas1[5'd16][0] :
                                    dut.i_dcache.datas0[5'd16][0],
                     selected_way ? dut.i_dcache.datas1[5'd16][1] :
                                    dut.i_dcache.datas0[5'd16][1],
                     selected_way ? dut.i_dcache.datas1[5'd16][2] :
                                    dut.i_dcache.datas0[5'd16][2],
                     selected_way ? dut.i_dcache.datas1[5'd16][3] :
                                    dut.i_dcache.datas0[5'd16][3]);
            $display("RESULT %0d %0d cycles=%0d latency=%0d retired=%0d early=%0d bg=%0d exmem=%0d memwb=%0d original_bg=%0d younger_bg=%0d branch_bg=%0d redirects_bg=%0d ifetch=%0d loaduse=%0d memstall=%0d reads=%0d responses=%0d writes=%0d",
                     workload, word_offset, execution_cycles,
                     completion_cycle - accept_cycle, retired_count,
                     early_completion_count, background_cycles, exmem_advances,
                     memwb_advances, original_load_retired_in_refill,
                     younger_retired_in_refill, branch_resolutions_in_refill,
                     redirects_in_refill, exposed_ifetch_stalls, load_use_stalls,
                     mem_stall_cycles, refill_read_count, refill_response_count,
                     backing_write_count);
            case_active = 1'b0;
            @(negedge clk);
        end
    endtask

    always @(posedge clk) begin
        if (rst) begin
            monitored_cycles = 0;
            execution_cycles = 0;
            acceptance_count = 0;
            completion_count = 0;
            early_completion_count = 0;
            refill_read_count = 0;
            refill_response_count = 0;
            backing_write_count = 0;
            retired_count = 0;
            accept_cycle = -1;
            completion_cycle = -1;
            background_cycles = 0;
            exmem_advances = 0;
            memwb_advances = 0;
            original_load_retired_in_refill = 0;
            younger_retired_in_refill = 0;
            branch_resolutions_in_refill = 0;
            redirects_in_refill = 0;
            exposed_ifetch_stalls = 0;
            load_use_stalls = 0;
            mem_stall_cycles = 0;
            case_halted = 0;
            early_seen = 1'b0;
        end else if (case_active) begin
            monitored_cycles = monitored_cycles + 1;
            if (!case_halted)
                execution_cycles = execution_cycles + 1;
            if (!case_halted && dut.mem_stall)
                mem_stall_cycles = mem_stall_cycles + 1;
            if (dut.ifid_hold && !dut.mem_stall)
                load_use_stalls = load_use_stalls + 1;
            if (dut.icache_busy && (dut.send_req || dut.req_pending))
                exposed_ifetch_stalls = exposed_ifetch_stalls + 1;

            if (dut.dcache_req_accept) begin
                acceptance_count = acceptance_count + 1;
                accept_cycle = monitored_cycles;
                if (acceptance_count != 1)
                    $fatal(1, "processor load accepted more than once");
            end
            if (dut.dcache_op_complete) begin
                completion_count = completion_count + 1;
                completion_cycle = monitored_cycles;
                if (completion_count != 1)
                    $fatal(1, "processor load completed more than once");
            end
            if (dut.dcache_early_complete) begin
                early_completion_count = early_completion_count + 1;
                if (early_completion_count != 1 ||
                    !dut.dmem_sent || dut.mem_stall ||
                    dut.loaded_data_mem !== refill_word(word_offset[1:0]))
                    $fatal(1, "early load completion contract failed");
            end

            if (dmem_ren && dmem_ready) begin
                refill_read_count = refill_read_count + 1;
                $display("MEM %0d %0d %08x R", workload, word_offset, dmem_addr);
            end
            if (dmem_wen && dmem_ready) begin
                backing_write_count = backing_write_count + 1;
                $display("MEM %0d %0d %08x W %08x", workload, word_offset,
                         dmem_addr, dmem_wdata);
            end
            if (dmem_valid)
                refill_response_count = refill_response_count + 1;

            if (early_seen && refill_active)
                background_cycles = background_cycles + 1;

            if (background_cycle && !dut.mem_stall && dut.valid_ex &&
                !dut.mem_read_en_ex && !dut.mem_wr_en_ex && !dut.ebreak_ex &&
                !dut.exmem_flush) begin
                exmem_advances = exmem_advances + 1;
                if (ENABLE && workload == 0 && word_offset == 0)
                    $display("ADV_EXMEM cycle=%0d pc=%08x inst=%08x refill_state=%0d response_word=%0d mem_stall=%b",
                             monitored_cycles, dut.pc_ex, dut.inst_ex,
                             dut.i_dcache.curr_state, dut.i_dcache.word_k,
                             dut.mem_stall);
            end
            if (background_cycle && !dut.mem_stall && dut.valid_mem &&
                !dut.mem_read_en_mem && !dut.mem_wr_en_mem && !dut.ebreak_mem) begin
                memwb_advances = memwb_advances + 1;
                if (ENABLE && workload == 0 && word_offset == 0)
                    $display("ADV_MEMWB cycle=%0d pc=%08x inst=%08x refill_state=%0d response_word=%0d",
                             monitored_cycles, dut.pc_mem, dut.inst_mem,
                             dut.i_dcache.curr_state, dut.i_dcache.word_k);
            end
            if (background_cycle && !dut.mem_stall && dut.valid_ex &&
                (dut.is_branch_ex || dut.is_jal_ex || dut.is_jalr_ex) &&
                !dut.target_misaligned_ex)
                branch_resolutions_in_refill = branch_resolutions_in_refill + 1;
            if (background_cycle && dut.fetch_redirect && !dut.mem_stall &&
                !dut.target_misaligned_ex)
                redirects_in_refill = redirects_in_refill + 1;

            if (ENABLE && workload == 0 && word_offset == 0 &&
                background_cycle && early_seen)
                $display("TRACE cycle=%0d refill_state=%0d response_word=%0d mem_stall=%b ex=%b:%08x mem=%b:%08x wb=%b:%08x retire=%b:%08x",
                         monitored_cycles, dut.i_dcache.curr_state,
                         dut.i_dcache.word_k, dut.mem_stall, dut.valid_ex,
                         dut.pc_ex, dut.valid_mem, dut.pc_mem, dut.valid_wb,
                         dut.pc_wb, retired, retire_pc);

            if (retired && !case_halted) begin
                retired_count = retired_count + 1;
                if (retire_trap)
                    $fatal(1, "unexpected architectural trap");
                $display("RET %0d %0d %08x %08x %0d %08x %08x %b %b",
                         workload, word_offset, retire_pc, retire_inst, retire_rd,
                         retire_wdata, retire_npc, retire_trap, retire_halt);
                if (background_cycle) begin
                    if (retire_pc == 32'd4)
                        original_load_retired_in_refill = original_load_retired_in_refill + 1;
                    else
                        younger_retired_in_refill = younger_retired_in_refill + 1;
                end
                if (retire_halt) begin
                    if (ENABLE && workload == 9 && refill_active &&
                        !dut.i_dcache.fill_done)
                        $fatal(1, "long non-memory sequence reached halt before refill completion");
                    case_halted = 1;
                    if (ENABLE && early_completion_count != 1)
                        $fatal(1, "enabled load did not complete early exactly once");
                    if (!ENABLE && early_completion_count != 0)
                        $fatal(1, "disabled load unexpectedly completed early");
                end
            end

            if (early_completion_count != 0)
                early_seen = 1'b1;
        end
    end

    integer workload_index;
    integer requested_word;
    initial begin
        case_active = 1'b0;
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

        for (workload_index = 0; workload_index < 10; workload_index = workload_index + 1)
            for (requested_word = 0; requested_word < 4; requested_word = requested_word + 1)
                run_case(workload_index, requested_word);

        $display("PASS: Stage 4 progression suite ENABLE=%0d LAT=%0d II=%0d",
                 ENABLE, LAT, II);
        $finish;
    end

    initial begin
        #2000000;
        $fatal(1, "Stage 4 progression suite timed out");
    end
endmodule
