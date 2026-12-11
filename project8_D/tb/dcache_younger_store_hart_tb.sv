`timescale 1ns/1ps

module dcache_younger_store_hart_tb #(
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

    function automatic [31:0] encode_s(
        input [11:0] immediate, input [4:0] rs2, input [4:0] rs1,
        input [2:0] funct3
    );
        encode_s = {immediate[11:5], rs2, rs1, funct3, immediate[4:0], 7'h23};
    endfunction

    reg [31:0] program_words [0:5];
    integer cycles;
    integer execution_cycles;
    integer retired_count;
    integer load_accepts;
    integer load_completions;
    integer store_accepts;
    integer store_completions;
    integer early_completions;
    integer refill_reads;
    integer refill_responses;
    integer store_enqueues;
    integer backing_writes;
    integer store_wait_cycles;
    integer case_offset;
    integer case_halted;
    integer index;
    reg case_active;
    reg wait_identity_valid;
    reg store_wait_active;
    reg store_accept_post_pending;
    reg [31:0] wait_pc, wait_inst, wait_addr, wait_data;
    reg [31:0] accepted_store_pc, accepted_store_addr;
    reg [3:0] wait_mask;
    reg accepted_store_complete;
    reg accepted_store_sent;

    wire refill_active = (dut.i_dcache.curr_state == 2'd1) ||
                         (dut.i_dcache.curr_state == 2'd2);

    task automatic initialize_word(input integer address, input [31:0] value);
        begin
            dmem.mem[address] = value[7:0];
            dmem.mem[address + 1] = value[15:8];
            dmem.mem[address + 2] = value[23:16];
            dmem.mem[address + 3] = value[31:24];
        end
    endtask

    task automatic build_program(input integer requested_word);
        reg [11:0] base;
        begin
            base = 12'h100 + requested_word * 4;
            program_words[0] = encode_i(base, 5'd0, 3'b000, 5'd1, 7'h13);
            program_words[1] = encode_i(12'h05a, 5'd0, 3'b000, 5'd2, 7'h13);
            program_words[2] = encode_i(12'd0, 5'd1, 3'b010, 5'd3, 7'h03);
            program_words[3] = encode_s(12'd0, 5'd2, 5'd1, 3'b010);
            program_words[4] = encode_i(12'd1, 5'd2, 3'b000, 5'd4, 7'h13);
            program_words[5] = 32'h00100073;
        end
    endtask

    task automatic load_instruction_cache;
        integer instruction_index;
        integer instruction_set;
        integer instruction_word;
        begin
            for (instruction_index = 0; instruction_index < 6; instruction_index = instruction_index + 1) begin
                instruction_set = instruction_index >> 2;
                instruction_word = instruction_index & 3;
                dut.i_icache.valid0[instruction_set] = 1'b1;
                dut.i_icache.tags0[instruction_set] = 23'd0;
                dut.i_icache.datas0[instruction_set][instruction_word] =
                    program_words[instruction_index];
            end
        end
    endtask

    always @(posedge clk) begin
        if (rst) begin
            cycles = 0;
            execution_cycles = 0;
            retired_count = 0;
            load_accepts = 0;
            load_completions = 0;
            store_accepts = 0;
            store_completions = 0;
            early_completions = 0;
            refill_reads = 0;
            refill_responses = 0;
            store_enqueues = 0;
            backing_writes = 0;
            store_wait_cycles = 0;
            wait_identity_valid = 1'b0;
            store_wait_active = 1'b0;
            store_accept_post_pending = 1'b0;
            case_halted = 0;
        end else if (case_active) begin
            cycles = cycles + 1;
            if (cycles > 20000)
                $fatal(1, "younger-store hart test timed out");

            if (dmem_ren && dmem_ready) begin
                refill_reads = refill_reads + 1;
                $display("READ %0d %08x", case_offset, dmem_addr);
            end
            if (dmem_valid)
                refill_responses = refill_responses + 1;
            if (dmem_wen && dmem_ready) begin
                backing_writes = backing_writes + 1;
                $display("WRITE %0d %08x %08x %x", case_offset,
                         dmem_addr, dmem_wdata, dmem_mask);
            end

            if (dut.dcache_req_accept) begin
                $display("REQ %0d %08x %08x %b", case_offset,
                         dut.pc_mem, dut.dmem_addr, dut.mem_wr_en_mem);
                if (dut.mem_read_en_mem)
                    load_accepts = load_accepts + 1;
                if (dut.mem_wr_en_mem) begin
                    store_accepts = store_accepts + 1;
                    accepted_store_pc = dut.pc_mem;
                    accepted_store_addr = dut.dmem_addr;
                    accepted_store_complete = dut.dcache_op_complete;
                    accepted_store_sent = dut.dmem_sent;
                    store_wait_active = 1'b0;
                    wait_identity_valid = 1'b0;
                    store_accept_post_pending = 1'b1;
                    $display("STORE_ACCEPT_PRE offset=%0d cycle=%0d pc=%08x addr=%08x accept=%b sent=%b complete=%b refill=%0d",
                             case_offset, cycles, dut.pc_mem, dut.dmem_addr,
                             dut.dcache_req_accept, dut.dmem_sent,
                             dut.dcache_op_complete, dut.i_dcache.curr_state);
                end
            end

            if (dut.dcache_op_complete) begin
                if (dut.mem_read_en_mem)
                    load_completions = load_completions + 1;
                if (dut.mem_wr_en_mem)
                    store_completions = store_completions + 1;
            end

            if (dut.i_dcache.o_early_complete) begin
                early_completions = early_completions + 1;
                if (!ENABLE || !dmem_valid || !dut.dmem_sent ||
                    dut.dcache_rdata !== dmem_rdata ||
                    dut.loaded_data_mem !== 32'h89abcdef ||
                    dut.mem_stall)
                    $fatal(1, "early load completion did not carry the correct data");
            end

            if (dut.i_dcache.store_ok) begin
                store_enqueues = store_enqueues + 1;
                if (!dut.mem_wr_en_mem || !dut.dcache_op_complete)
                    $fatal(1, "store FIFO enqueue did not belong to a completing MEM store");
            end

            if (ENABLE && refill_active && dut.i_dcache.early_done &&
                dut.dcache_req_present && dut.mem_wr_en_mem &&
                !dut.dcache_req_accept && !dut.dmem_sent) begin
                if (!dut.mem_stall || !dut.valid_mem || dut.mem_read_en_mem ||
                    !dut.i_dcache.i_req_wen || dut.i_dcache.store_ok ||
                    dut.i_dcache.start_miss || dut.i_dcache.victim_restore)
                    $fatal(1, "waiting store changed D-cache state or escaped MEM stall");
                if (wait_identity_valid &&
                    (dut.pc_mem !== wait_pc || dut.inst_mem !== wait_inst ||
                     dut.dmem_addr !== wait_addr || dut.mem_mask !== wait_mask ||
                     dut.dmem_wdata !== wait_data))
                    $fatal(1, "younger store identity changed while waiting");
                wait_pc = dut.pc_mem;
                wait_inst = dut.inst_mem;
                wait_addr = dut.dmem_addr;
                wait_mask = dut.mem_mask;
                wait_data = dut.dmem_wdata;
                wait_identity_valid = 1'b1;
                store_wait_active = 1'b1;
                store_wait_cycles = store_wait_cycles + 1;
                $display("STORE_WAIT_PRE offset=%0d cycle=%0d pc=%08x inst=%08x addr=%08x mask=%b data=%08x present=%b accept=%b sent=%b complete=%b state=%0d line=%07x req=%0d resp=%0d mem_valid=%b mem_data=%08x mem_stall=%b wb_valid=%b wb_pc=%08x",
                         case_offset, cycles, dut.pc_mem, dut.inst_mem,
                         dut.dmem_addr, dut.mem_mask, dut.dmem_wdata,
                         dut.dcache_req_present, dut.dcache_req_accept,
                         dut.dmem_sent, dut.dcache_op_complete,
                         dut.i_dcache.curr_state, dut.i_dcache.refill_line,
                         dut.i_dcache.send_word, dut.i_dcache.word_k,
                         dmem_valid, dmem_rdata, dut.mem_stall, dut.valid_wb,
                         dut.pc_wb);
            end

            if (retired) begin
                if (retire_trap)
                    $fatal(1, "unexpected trap at PC %h", retire_pc);
                retired_count = retired_count + 1;
                if (retire_pc == 32'd8 &&
                    (retire_rd !== 5'd3 || retire_wdata !== 32'h89abcdef))
                    $fatal(1, "original load retired with incorrect data");
                $display("RET %0d %08x %08x %0d %08x", case_offset,
                         retire_pc, retire_inst, retire_rd, retire_wdata);
                if (retire_halt) begin
                    case_halted = 1;
                    execution_cycles = cycles;
                    if (retired_count != 6 ||
                        load_accepts != 1 || load_completions != 1 ||
                        store_accepts != 1 || store_completions != 1 ||
                        store_enqueues != 1 || early_completions != (ENABLE ? 1 : 0) ||
                        refill_reads != 4 || refill_responses != 4)
                        $fatal(1, "transaction counts do not reconcile");
                    if (ENABLE && case_offset < 3 && store_wait_cycles == 0)
                        $fatal(1, "younger store did not wait for the background refill");
                    if (!ENABLE && store_wait_cycles != 0)
                        $fatal(1, "disabled mode unexpectedly counted an early-refill wait");
                end
            end
        end
    end

    always @(negedge clk) begin
        if (!rst && case_active && store_wait_active)
            $display("STORE_WAIT_POST offset=%0d cycle=%0d pc=%08x addr=%08x present=%b accept=%b sent=%b complete=%b state=%0d line=%07x mem_stall=%b wb_valid=%b wb_pc=%08x",
                     case_offset, cycles, dut.pc_mem, dut.dmem_addr,
                     dut.dcache_req_present, dut.dcache_req_accept,
                     dut.dmem_sent, dut.dcache_op_complete,
                     dut.i_dcache.curr_state, dut.i_dcache.refill_line,
                     dut.mem_stall, dut.valid_wb, dut.pc_wb);
        if (!rst && case_active && store_accept_post_pending) begin
            store_accept_post_pending = 1'b0;
            $display("STORE_ACCEPT_POST offset=%0d cycle=%0d store_pc=%08x store_addr=%08x accepted=1 completed_pre=%b sent_pre=%b sent_after=%b next_mem_pc=%08x mem_stall_after=%b",
                     case_offset, cycles, accepted_store_pc,
                     accepted_store_addr, accepted_store_complete,
                     accepted_store_sent, dut.dmem_sent, dut.pc_mem, dut.mem_stall);
        end
    end

    task automatic run_case(input integer requested_word);
        integer memory_byte;
        integer base_address;
        integer register_index;
        begin
            case_offset = requested_word;
            case_active = 1'b0;
            @(negedge clk);
            rst = 1'b1;
            repeat (3) @(posedge clk);
            @(negedge clk);
            rst = 1'b0;

            build_program(requested_word);
            base_address = 'h100 + requested_word * 4;
            initialize_word(base_address, 32'h89abcdef);
            load_instruction_cache();
            case_active = 1'b1;

            wait(case_halted);
            wait(dut.i_dcache.curr_state == 2'd0 &&
                 dut.i_dcache.buf_count == 3'd0);
            repeat (5 * II + LAT + 2) @(negedge clk);
            @(negedge clk);
            if (dmem.mem[base_address] !== 8'h5a ||
                dmem.mem[base_address + 1] !== 8'h00 ||
                dmem.mem[base_address + 2] !== 8'h00 ||
                dmem.mem[base_address + 3] !== 8'h00 ||
                backing_writes != 1)
                $fatal(1, "backing store did not commit exactly to the requested word");
            if (store_wait_cycles == 0 && ENABLE && requested_word < 3)
                $fatal(1, "store waiting trace was not observed");

            $write("ARCH %0d", requested_word);
            for (register_index = 1; register_index < 32; register_index = register_index + 1)
                $write(" %08x", dut.i_rf.register_file[register_index]);
            $display("");
            $display("RESULT %0d cycles=%0d retired=%0d load_accepts=%0d load_completes=%0d store_accepts=%0d store_completes=%0d early=%0d reads=%0d responses=%0d enqueues=%0d writes=%0d wait=%0d",
                     requested_word, execution_cycles, retired_count, load_accepts,
                     load_completions, store_accepts, store_completions,
                     early_completions, refill_reads, refill_responses,
                     store_enqueues, backing_writes, store_wait_cycles);
            case_active = 1'b0;
        end
    endtask

    integer requested_word;
    initial begin
        case_active = 1'b0;
        for (index = 0; index < 4096; index = index + 1) begin
            imem.mem[index] = 8'd0;
            dmem.mem[index] = 8'd0;
        end
        for (requested_word = 0; requested_word < 4; requested_word = requested_word + 1)
            run_case(requested_word);
        $display("PASS: Stage 6 younger-store hart suite ENABLE=%0d LAT=%0d II=%0d",
                 ENABLE, LAT, II);
        $finish;
    end

    initial begin
        #500000;
        $fatal(1, "Stage 6 younger-store hart suite timed out");
    end
endmodule
