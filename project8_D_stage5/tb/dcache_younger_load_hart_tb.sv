`timescale 1ns/1ps

module dcache_younger_load_hart_tb #(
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

    memory #(.SIZE(4096), .LATENCY(LAT), .INTERVAL(II)) imem (
        .i_clk(clk), .i_rst(rst), .o_ready(imem_ready),
        .i_addr(imem_addr), .i_ren(imem_ren), .i_wen(1'b0),
        .i_mask(4'hf), .i_wdata(32'd0), .o_valid(imem_valid),
        .o_rdata(imem_rdata)
    );

    memory #(.SIZE(4096), .LATENCY(LAT), .INTERVAL(II)) dmem (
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

    reg [31:0] program_words [0:63];
    reg expected_retire [0:63];
    reg retired_pc [0:63];
    reg completion_seen [0:63];
    reg [31:0] completion_data [0:63];
    reg early_pc_seen [0:63];
    integer workload;
    integer word_offset;
    integer program_length;
    integer expected_retired_count;
    integer cycles;
    integer execution_cycles;
    integer retired_count;
    integer accepted_count;
    integer completed_count;
    integer early_count;
    integer refill_reads;
    integer refill_responses;
    integer backing_writes;
    integer younger_wait_cycles;
    integer background_cycles;
    integer exmem_progress;
    integer memwb_progress;
    integer original_retired_in_refill;
    integer younger_retired_in_refill;
    integer branch_resolutions_in_refill;
    integer redirects_in_refill;
    integer exposed_ifetch_stalls;
    integer load_use_stalls;
    integer mem_stall_cycles;
    integer first_load_pc;
    integer case_halted;
    reg case_active;
    reg early_seen;
    reg wait_seen;
    reg wait_identity_valid;
    reg trace_wait_pending;
    reg trace_wait_printed;
    reg [31:0] wait_pc, wait_inst, wait_addr;
    reg [31:0] early_edge_pc, early_edge_inst, early_edge_data;
    reg wait_valid, wait_read, wait_write;
    integer set_id, word_in_line, byte_id;
    integer build_index;
    integer tail_index;
    reg [31:0] expected_value;
    wire refill_active = (dut.i_dcache.curr_state == 2'd1) ||
                         (dut.i_dcache.curr_state == 2'd2);

    task automatic emit(input [31:0] instruction);
        begin
            program_words[program_length] = instruction;
            expected_retire[program_length] = 1'b1;
            program_length = program_length + 1;
        end
    endtask

    task automatic emit_load(
        input [4:0] destination,
        input [4:0] base,
        input [11:0] immediate,
        input [2:0] funct3
    );
        begin
            emit(encode_i(immediate, base, funct3, destination, 7'h03));
        end
    endtask

    task automatic build_program(input integer which);
        integer gap;
        integer next_word;
        begin
            program_length = 0;
            expected_retired_count = 0;
            emit(encode_i(12'h100, 5'd0, 3'b000, 5'd1, 7'h13));
            case (which)
                0: emit(encode_i(12'h120, 5'd0, 3'b000, 5'd3, 7'h13));
                5: begin
                    emit(encode_i(12'h300, 5'd0, 3'b000, 5'd3, 7'h13));
                    emit(encode_i(12'd0, 5'd1, 3'b000, 5'd4, 7'h13));
                end
                6, 7, 8, 9, 12: emit(encode_i(12'h120, 5'd0, 3'b000, 5'd3, 7'h13));
                13: begin
                    emit(encode_i(12'h120, 5'd0, 3'b000, 5'd3, 7'h13));
                    emit(encode_i(12'h140, 5'd0, 3'b000, 5'd4, 7'h13));
                end
                default: begin end
            endcase

            first_load_pc = program_length * 4;
            emit_load(5'd2, 5'd1, word_offset * 4, 3'b010);
            case (which)
                0: emit_load(5'd4, 5'd3, 12'd0, 3'b010);
                1: emit_load(5'd3, 5'd2, 12'd0, 3'b010);
                2: begin
                    emit_load(5'd3, 5'd2, 12'd0, 3'b010);
                    emit_load(5'd4, 5'd3, 12'd0, 3'b010);
                end
                3: begin
                    next_word = (word_offset + 1) & 3;
                    emit_load(5'd3, 5'd1, next_word * 4, 3'b010);
                end
                4: emit_load(5'd3, 5'd1, 12'd16, 3'b010);
                5: begin
                    emit_load(5'd3, 5'd3, 12'd0, 3'b010);
                    emit_load(5'd4, 5'd4, word_offset * 4, 3'b010);
                end
                6, 7, 8, 9: begin
                    gap = which - 5;
                    for (build_index = 0; build_index < gap; build_index = build_index + 1)
                        emit(encode_i(build_index + 1, 5'd0, 3'b000,
                                      build_index + 5, 7'h13));
                    emit_load(5'd4, 5'd3, 12'd0, 3'b010);
                end
                10: begin
                    emit(encode_i(12'd0, 5'd2, 3'b000, 5'd3, 7'h13));
                    emit_load(5'd4, 5'd3, 12'd0, 3'b010);
                end
                11: begin
                    emit(encode_b(3'b000, 5'd2, 5'd2, 8));
                    emit(encode_i(12'd99, 5'd0, 3'b000, 5'd26, 7'h13));
                    expected_retire[program_length - 1] = 1'b0;
                    emit_load(5'd3, 5'd2, 12'd0, 3'b010);
                end
                12: begin
                    emit_load(5'd4, 5'd3, 12'd3, 3'b000);
                    emit_load(5'd5, 5'd3, 12'd3, 3'b100);
                    emit_load(5'd6, 5'd3, 12'd2, 3'b001);
                    emit_load(5'd7, 5'd3, 12'd2, 3'b101);
                end
                13: begin
                    emit_load(5'd3, 5'd3, 12'd0, 3'b010);
                    emit_load(5'd4, 5'd4, 12'd0, 3'b010);
                end
                default: $fatal(1, "unknown younger-load workload %0d", which);
            endcase

            for (tail_index = 0; tail_index < 16; tail_index = tail_index + 1)
                emit(encode_i(tail_index + 1, 5'd0, 3'b000,
                              (tail_index % 20) + 10, 7'h13));
            emit(32'h00100073);
            for (build_index = 0; build_index < program_length; build_index = build_index + 1)
                expected_retired_count = expected_retired_count + expected_retire[build_index];
        end
    endtask

    function automatic [31:0] load_expected(
        input [31:0] address,
        input [3:0] mask,
        input [2:0] funct3
    );
        reg [31:0] raw;
        reg [7:0] selected_byte;
        reg [15:0] selected_half;
        begin
            raw = {dmem.mem[address + 3], dmem.mem[address + 2],
                   dmem.mem[address + 1], dmem.mem[address]};
            selected_byte = 8'd0;
            selected_half = 16'd0;
            case (mask)
                4'b0001: selected_byte = raw[7:0];
                4'b0010: selected_byte = raw[15:8];
                4'b0100: selected_byte = raw[23:16];
                4'b1000: selected_byte = raw[31:24];
                default: selected_byte = 8'd0;
            endcase
            case (mask)
                4'b0011: selected_half = raw[15:0];
                4'b1100: selected_half = raw[31:16];
                default: selected_half = 16'd0;
            endcase
            case (funct3)
                3'b000: load_expected = {{24{selected_byte[7]}}, selected_byte};
                3'b100: load_expected = {24'd0, selected_byte};
                3'b001: load_expected = {{16{selected_half[15]}}, selected_half};
                3'b101: load_expected = {16'd0, selected_half};
                3'b010: load_expected = raw;
                default: load_expected = 32'd0;
            endcase
        end
    endfunction

    task automatic check_wait_identity;
        begin
            if (!dut.dcache_req_present || dut.dcache_req_accept ||
                dut.dmem_sent || !dut.mem_stall || !dut.valid_mem ||
                !dut.mem_read_en_mem || dut.mem_wr_en_mem ||
                !refill_active || !dut.i_dcache.early_done)
                $fatal(1, "younger load wait did not preserve the Stage 2 transaction contract");
            if (wait_identity_valid &&
                (dut.pc_mem !== wait_pc || dut.inst_mem !== wait_inst ||
                 dut.dmem_addr !== wait_addr ||
                 dut.valid_mem !== wait_valid ||
                 dut.mem_read_en_mem !== wait_read ||
                 dut.mem_wr_en_mem !== wait_write))
                $fatal(1, "younger load MEM identity changed while unaccepted");
            wait_pc = dut.pc_mem;
            wait_inst = dut.inst_mem;
            wait_addr = dut.dmem_addr;
            wait_valid = dut.valid_mem;
            wait_read = dut.mem_read_en_mem;
            wait_write = dut.mem_wr_en_mem;
            wait_identity_valid = 1'b1;
            wait_seen = 1'b1;
            younger_wait_cycles = younger_wait_cycles + 1;
            if (workload == 0 && word_offset == 0 && !trace_wait_printed) begin
                trace_wait_printed = 1'b1;
                trace_wait_pending = 1'b1;
                $display("WAIT_PRE case=%0d offset=%0d cycle=%0d pc=%08x valid=%b addr=%08x word=%0d present=%b accept=%b sent=%b complete=%b refill_state=%0d line=%07x req_count=%0d resp_count=%0d mem_valid=%b mem_data=%08x dcache_data=%08x extended=%08x mem_stall=%b wb_valid=%b wb_pc=%08x wb_data=%08x",
                         workload, word_offset, cycles, dut.pc_mem, dut.valid_mem,
                         dut.dmem_addr, dut.alu_result_mem[3:2], dut.dcache_req_present,
                         dut.dcache_req_accept, dut.dmem_sent, dut.dcache_op_complete,
                         dut.i_dcache.curr_state, dut.i_dcache.refill_line,
                         dut.i_dcache.send_word, dut.i_dcache.word_k,
                         dmem_valid, dmem_rdata, dut.dcache_rdata,
                         dut.loaded_data_mem, dut.mem_stall, dut.valid_wb,
                         dut.pc_wb, dut.loaded_data_wb);
            end
        end
    endtask

    always @(posedge clk) begin
        if (rst) begin
            cycles = 0;
            execution_cycles = 0;
            retired_count = 0;
            accepted_count = 0;
            completed_count = 0;
            early_count = 0;
            refill_reads = 0;
            refill_responses = 0;
            backing_writes = 0;
            younger_wait_cycles = 0;
            background_cycles = 0;
            exmem_progress = 0;
            memwb_progress = 0;
            original_retired_in_refill = 0;
            younger_retired_in_refill = 0;
            branch_resolutions_in_refill = 0;
            redirects_in_refill = 0;
            exposed_ifetch_stalls = 0;
            load_use_stalls = 0;
            mem_stall_cycles = 0;
            wait_seen = 1'b0;
            wait_identity_valid = 1'b0;
            trace_wait_pending = 1'b0;
            trace_wait_printed = 1'b0;
            early_seen = 1'b0;
            case_halted = 0;
            for (integer n = 0; n < 64; n = n + 1) begin
                retired_pc[n] = 1'b0;
                completion_seen[n] = 1'b0;
                early_pc_seen[n] = 1'b0;
                completion_data[n] = 32'd0;
            end
        end else if (case_active) begin
            cycles = cycles + 1;
            if (cycles > 200000)
                $fatal(1, "younger-load hart test execution timeout");
            if (!case_halted && dut.mem_stall)
                mem_stall_cycles = mem_stall_cycles + 1;
            if (dut.ifid_hold && !dut.mem_stall)
                load_use_stalls = load_use_stalls + 1;
            if (dut.icache_busy && (dut.send_req || dut.req_pending))
                exposed_ifetch_stalls = exposed_ifetch_stalls + 1;
            if (dmem_ren && dmem_ready)
            begin
                refill_reads = refill_reads + 1;
                $display("MEM %0d %0d %08x R", workload, word_offset, dmem_addr);
            end
            if (dmem_valid)
                refill_responses = refill_responses + 1;
            if (dmem_wen && dmem_ready) begin
                backing_writes = backing_writes + 1;
                $fatal(1, "load-only hart test issued a backing-memory write");
            end

            if (refill_active && dut.dcache_req_accept)
                $fatal(1, "a processor load was accepted while a background refill owned the D-cache");
            if (dut.dcache_req_accept) begin
                accepted_count = accepted_count + 1;
                wait_identity_valid = 1'b0;
                $display("REQ %0d %0d %0d %08x %08x", workload, word_offset,
                         cycles, dut.pc_mem, dut.dmem_addr);
            end
            if (dut.dcache_op_complete) begin
                if (!(dut.dmem_sent || dut.dcache_req_accept))
                    $fatal(1, "D-cache completed a load without a pending or same-cycle accepted request");
                if (!dut.valid_mem || !dut.mem_read_en_mem || dut.mem_wr_en_mem)
                    $fatal(1, "load completion was not owned by a valid MEM-stage load");
                expected_value = load_expected(dut.dmem_addr, dut.mem_mask,
                                                dut.inst_mem[14:12]);
                if (dut.loaded_data_mem !== expected_value)
                    $fatal(1, "load data mismatch at PC %h: got %h expected %h",
                           dut.pc_mem, dut.loaded_data_mem, expected_value);
                completed_count = completed_count + 1;
                if (completion_seen[dut.pc_mem[7:2]])
                    $fatal(1, "load PC completed more than once");
                completion_seen[dut.pc_mem[7:2]] = 1'b1;
                completion_data[dut.pc_mem[7:2]] = expected_value;
            end
            if (dut.dcache_early_complete) begin
                early_count = early_count + 1;
                if (early_pc_seen[dut.pc_mem[7:2]])
                    $fatal(1, "load completed early more than once at PC %h", dut.pc_mem);
                early_pc_seen[dut.pc_mem[7:2]] = 1'b1;
                if (!ENABLE || !dut.dmem_sent || !dut.dcache_op_complete ||
                    dut.mem_stall || !dmem_valid ||
                    dut.dcache_rdata !== dmem_rdata)
                    $fatal(1, "early completion violated request ownership or response data");
                early_seen = 1'b1;
                early_edge_pc = dut.pc_mem;
                early_edge_inst = dut.inst_mem;
                early_edge_data = expected_value;
                $display("EARLY_PRE case=%0d offset=%0d cycle=%0d pc=%08x valid=%b addr=%08x word=%0d present=%b accept=%b sent=%b state=%0d line=%07x req_count=%0d resp_count=%0d mem_valid=%b mem_data=%08x cache_data=%08x extended=%08x complete=%b stall=%b wb_valid=%b wb_data=%08x",
                         workload, word_offset, cycles, dut.pc_mem, dut.valid_mem,
                         dut.dmem_addr, dut.i_dcache.refill_word,
                         dut.dcache_req_present, dut.dcache_req_accept,
                         dut.dmem_sent, dut.i_dcache.curr_state,
                         dut.i_dcache.refill_line, dut.i_dcache.send_word,
                         dut.i_dcache.word_k, dmem_valid, dmem_rdata,
                         dut.dcache_rdata, dut.loaded_data_mem,
                         dut.dcache_op_complete, dut.mem_stall,
                         dut.valid_wb, dut.loaded_data_wb);
            end

            if (ENABLE && dut.i_dcache.early_done && refill_active &&
                dut.dcache_req_present && !dut.dcache_req_accept &&
                !dut.dmem_sent)
                check_wait_identity();

            if (early_seen && refill_active) begin
                background_cycles = background_cycles + 1;
                if (!dut.mem_stall && dut.valid_ex &&
                    !dut.mem_read_en_ex && !dut.mem_wr_en_ex &&
                    !dut.ebreak_ex && !dut.exmem_flush)
                    exmem_progress = exmem_progress + 1;
                if (!dut.mem_stall && dut.valid_mem &&
                    !dut.mem_read_en_mem && !dut.mem_wr_en_mem &&
                    !dut.ebreak_mem)
                    memwb_progress = memwb_progress + 1;
                if ((dut.is_branch_ex || dut.is_jal_ex || dut.is_jalr_ex) &&
                    !dut.target_misaligned_ex)
                    branch_resolutions_in_refill = branch_resolutions_in_refill + 1;
                if (dut.fetch_redirect && !dut.target_misaligned_ex)
                    redirects_in_refill = redirects_in_refill + 1;
            end

            if (retired && !case_halted) begin
                if (retire_trap)
                    $fatal(1, "unexpected trap at PC %h", retire_pc);
                retired_count = retired_count + 1;
                if (retire_pc[7:2] >= program_length ||
                    !expected_retire[retire_pc[7:2]] ||
                    retired_pc[retire_pc[7:2]])
                    $fatal(1, "unexpected or duplicate retirement at PC %h", retire_pc);
                retired_pc[retire_pc[7:2]] = 1'b1;
                if (retire_inst[6:0] == 7'h03) begin
                    if (!completion_seen[retire_pc[7:2]] ||
                        retire_wdata !== completion_data[retire_pc[7:2]])
                        $fatal(1, "load retired with data other than its completed response");
                end
                if (early_seen && refill_active) begin
                    if (retire_pc == first_load_pc)
                        original_retired_in_refill = original_retired_in_refill + 1;
                    else
                        younger_retired_in_refill = younger_retired_in_refill + 1;
                end
                $display("RET %0d %0d %08x %08x %0d %08x %08x %b",
                         workload, word_offset, retire_pc, retire_inst,
                         retire_rd, retire_wdata, retire_npc, retire_halt);
                if (retire_halt) begin
                    case_halted = 1;
                    execution_cycles = cycles;
                    if (retired_count != expected_retired_count)
                        $fatal(1, "retired %0d instructions, expected %0d",
                               retired_count, expected_retired_count);
                    if (accepted_count != completed_count)
                        $fatal(1, "processor loads accepted/completed %0d/%0d",
                               accepted_count, completed_count);
                    if (ENABLE && early_count == 0)
                        $fatal(1, "enabled test did not exercise early completion");
                    if (!ENABLE && early_count != 0)
                        $fatal(1, "disabled test unexpectedly completed early");
                end
            end

        end
    end

    always @(posedge clk) begin
        if (!rst && case_active && trace_wait_pending) begin
            trace_wait_pending = 1'b0;
            #1;
            $display("WAIT_POST case=%0d offset=%0d cycle=%0d pc=%08x valid=%b addr=%08x present=%b accept=%b sent=%b complete=%b refill_state=%0d line=%07x mem_stall=%b wb_valid=%b wb_pc=%08x wb_data=%08x",
                     workload, word_offset, cycles, dut.pc_mem, dut.valid_mem,
                     dut.dmem_addr, dut.dcache_req_present, dut.dcache_req_accept,
                     dut.dmem_sent, dut.dcache_op_complete, dut.i_dcache.curr_state,
                     dut.i_dcache.refill_line, dut.mem_stall, dut.valid_wb,
                     dut.pc_wb, dut.loaded_data_wb);
        end
    end

    always @(posedge clk) begin
        if (!rst && case_active && dut.dcache_early_complete) begin
            #1;
            if (!dut.valid_wb || dut.loaded_data_wb !== early_edge_data ||
                dut.inst_wb !== early_edge_inst || dut.pc_wb !== early_edge_pc)
                $fatal(1, "MEM/WB did not capture the early load at its completion edge");
            $display("EARLY_POST case=%0d offset=%0d cycle=%0d wb_valid=%b wb_pc=%08x wb_data=%08x wb_inst=%08x refill_state=%0d younger_stall=%b",
                     workload, word_offset, cycles, dut.valid_wb, dut.pc_wb,
                     dut.loaded_data_wb, dut.inst_wb, dut.i_dcache.curr_state,
                     dut.mem_stall);
        end
    end

    task automatic initialize_word(input integer address, input [31:0] value);
        begin
            dmem.mem[address] = value[7:0];
            dmem.mem[address + 1] = value[15:8];
            dmem.mem[address + 2] = value[23:16];
            dmem.mem[address + 3] = value[31:24];
        end
    endtask

    task automatic check_refill_installations;
        integer line_addr;
        integer line_word;
        integer selected_way;
        reg line_found;
        reg [31:0] data;
        begin
            for (line_addr = 'h100; line_addr <= 'h300; line_addr = line_addr + 16) begin
                if (line_addr == 'h100 || line_addr == 'h110 ||
                    line_addr == 'h120 || line_addr == 'h140 ||
                    line_addr == 'h200 || line_addr == 'h240 ||
                    line_addr == 'h300) begin
                    line_found = 1'b0;
                    selected_way = 0;
                    if (dut.i_dcache.valid0[line_addr[8:4]] &&
                        dut.i_dcache.tags0[line_addr[8:4]] == line_addr[31:9]) begin
                        line_found = 1'b1;
                        selected_way = 0;
                    end
                    if (dut.i_dcache.valid1[line_addr[8:4]] &&
                        dut.i_dcache.tags1[line_addr[8:4]] == line_addr[31:9]) begin
                        line_found = 1'b1;
                        selected_way = 1;
                    end
                    if (line_found) begin
                        for (line_word = 0; line_word < 4; line_word = line_word + 1) begin
                            data = {dmem.mem[line_addr + line_word * 4 + 3],
                                    dmem.mem[line_addr + line_word * 4 + 2],
                                    dmem.mem[line_addr + line_word * 4 + 1],
                                    dmem.mem[line_addr + line_word * 4]};
                            if ((selected_way == 0 &&
                                 dut.i_dcache.datas0[line_addr[8:4]][line_word] !== data) ||
                                (selected_way == 1 &&
                                 dut.i_dcache.datas1[line_addr[8:4]][line_word] !== data))
                                $fatal(1, "installed refill data mismatch at %h", line_addr + line_word * 4);
                        end
                    end else if (dut.i_dcache.i_victim.valid &&
                                 dut.i_dcache.i_victim.line_addr == line_addr[31:4]) begin
                        for (line_word = 0; line_word < 4; line_word = line_word + 1) begin
                            data = {dmem.mem[line_addr + line_word * 4 + 3],
                                    dmem.mem[line_addr + line_word * 4 + 2],
                                    dmem.mem[line_addr + line_word * 4 + 1],
                                    dmem.mem[line_addr + line_word * 4]};
                            if (dut.i_dcache.i_victim.line_data[line_word * 32 +: 32] !== data)
                                $fatal(1, "victim refill data mismatch at %h", line_addr + line_word * 4);
                        end
                    end
                end
            end
        end
    endtask

    task automatic run_case(input integer which, input integer requested_word);
        integer index;
        integer arch_reg;
        begin
            workload = which;
            word_offset = requested_word;
            case_active = 1'b0;
            @(negedge clk);
            rst = 1'b1;
            repeat (3) @(posedge clk);
            @(negedge clk);
            rst = 1'b0;

            for (index = 0; index < 64; index = index + 1) begin
                program_words[index] = 32'h00000013;
                expected_retire[index] = 1'b0;
            end
            build_program(which);
            for (index = 0; index < 64; index = index + 1) begin
                set_id = index >> 2;
                word_in_line = index & 3;
                dut.i_icache.valid0[set_id] = 1'b1;
                dut.i_icache.tags0[set_id] = 23'd0;
                dut.i_icache.datas0[set_id][word_in_line] = program_words[index];
            end

            case_active = 1'b1;
            $display("CASE %0d %0d", workload, word_offset);
            wait(case_halted);
            wait(dut.i_dcache.curr_state == 2'd0 &&
                 dut.i_dcache.refill_assert_active == 1'b0);
            @(negedge clk);
            if (accepted_count != completed_count ||
                early_count != (ENABLE ?
                    ((which == 2 || which == 13) ? 3 :
                     (which == 3) ? 1 : 2) : 0))
                $fatal(1, "processor transaction or early completion count was incorrect");
            if (refill_reads !=
                ((which == 2 || which == 13) ? 12 :
                 (which == 3) ? 4 : 8) ||
                refill_responses != refill_reads)
                $fatal(1, "backing refill/read response count mismatch");
            if (which == 13 && refill_reads != 12)
                $fatal(1, "consecutive early-restart workload did not refill all three lines");
            if (which == 11 && dut.i_rf.register_file[26] !== 32'd0)
                $fatal(1, "wrong-path dependent-branch instruction changed architectural state");
            if (ENABLE && which == 0 && word_offset < 3 && !wait_seen)
                $fatal(1, "back-to-back younger load never waited during the original refill");
            check_refill_installations();

            $write("ARCH %0d %0d", workload, word_offset);
            for (arch_reg = 1; arch_reg < 32; arch_reg = arch_reg + 1)
                $write(" %08x", dut.i_rf.register_file[arch_reg]);
            $display("");
            $display("RESULT %0d %0d cycles=%0d total=%0d retired=%0d accepts=%0d completes=%0d early=%0d reads=%0d responses=%0d writes=%0d wait=%0d bg=%0d exmem=%0d memwb=%0d original_retired=%0d younger_retired=%0d branch_bg=%0d redirects_bg=%0d ifetch=%0d loaduse=%0d memstall=%0d",
                     workload, word_offset, execution_cycles, cycles, retired_count,
                     accepted_count, completed_count, early_count,
                     refill_reads, refill_responses, backing_writes,
                     younger_wait_cycles, background_cycles, exmem_progress,
                     memwb_progress, original_retired_in_refill,
                     younger_retired_in_refill, branch_resolutions_in_refill,
                     redirects_in_refill, exposed_ifetch_stalls,
                     load_use_stalls, mem_stall_cycles);
            case_active = 1'b0;
            @(negedge clk);
        end
    endtask

    task automatic run_reset_while_waiting;
        integer index;
        integer accepted_before_reset;
        integer completed_before_reset;
        begin
            workload = 14;
            word_offset = 0;
            case_active = 1'b0;
            @(negedge clk);
            rst = 1'b1;
            repeat (3) @(posedge clk);
            @(negedge clk);
            rst = 1'b0;
            for (index = 0; index < 64; index = index + 1) begin
                program_words[index] = 32'h00000013;
                expected_retire[index] = 1'b0;
            end
            build_program(0);
            for (index = 0; index < 64; index = index + 1) begin
                dut.i_icache.valid0[index >> 2] = 1'b1;
                dut.i_icache.tags0[index >> 2] = 23'd0;
                dut.i_icache.datas0[index >> 2][index & 3] = program_words[index];
            end
            case_active = 1'b1;
            wait(wait_seen);
            @(negedge clk);
            accepted_before_reset = accepted_count;
            completed_before_reset = completed_count;
            if (accepted_before_reset != 1 || completed_before_reset != 1 ||
                dut.dmem_sent || !refill_active || !dut.dcache_req_present)
                $fatal(1, "reset test did not reach an unaccepted younger load during background refill");
            case_active = 1'b0;
            rst = 1'b1;
            repeat (3) @(posedge clk);
            #1;
            if (dut.i_dcache.curr_state !== 2'd0 ||
                dut.i_dcache.refill_assert_active !== 1'b0 ||
                dut.dmem_sent !== 1'b0 || dut.dcache_req_accept ||
                dut.dcache_op_complete)
                $fatal(1, "reset did not cancel the active refill and unaccepted younger load");
            $display("RESET_WAIT_PASS accepted_before=%0d completed_before=%0d",
                     accepted_before_reset, completed_before_reset);
            @(negedge clk);
            rst = 1'b0;
        end
    endtask

    integer mem_byte;
    integer line_word;
    integer workload_index;
    integer requested_word;
    initial begin
        case_active = 1'b0;
        for (mem_byte = 0; mem_byte < 4096; mem_byte = mem_byte + 1) begin
            imem.mem[mem_byte] = 8'd0;
            dmem.mem[mem_byte] = 8'd0;
        end
        for (line_word = 0; line_word < 4; line_word = line_word + 1) begin
            initialize_word('h100 + line_word * 4, 'h200 + line_word * 4);
            initialize_word('h200 + line_word * 4, 'h240 + line_word * 4);
            initialize_word('h240 + line_word * 4,
                            line_word == 0 ? 32'h80FF7F01 :
                            line_word == 1 ? 32'h12345678 :
                            line_word == 2 ? 32'h89ABCDEF : 32'hFEDCBA98);
            initialize_word('h120 + line_word * 4,
                            line_word == 0 ? 32'h80FF7F01 :
                            line_word == 1 ? 32'h12345678 :
                            line_word == 2 ? 32'h89ABCDEF : 32'hFEDCBA98);
            initialize_word('h140 + line_word * 4, 32'h14000000 + line_word);
            initialize_word('h300 + line_word * 4, 32'h30000000 + line_word);
        end
        for (line_word = 0; line_word < 4; line_word = line_word + 1)
            initialize_word('h110 + line_word * 4, 32'h11000000 + line_word);

        for (workload_index = 0; workload_index < 14; workload_index = workload_index + 1)
            for (requested_word = 0; requested_word < 4; requested_word = requested_word + 1)
                run_case(workload_index, requested_word);

        if (ENABLE)
            run_reset_while_waiting();
        $display("PASS: Stage 5 younger-load hart suite ENABLE=%0d LAT=%0d II=%0d",
                 ENABLE, LAT, II);
        $finish;
    end

    initial begin
        #5000000;
        $fatal(1, "Stage 5 younger-load hart suite timed out");
    end
endmodule
