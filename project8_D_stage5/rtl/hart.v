`default_nettype none

module hart #(
    // After reset, the program counter (PC) should be initialized to this
    // address and start executing instructions from there.
    parameter RESET_ADDR = 32'h00000000,
    parameter [0:0] EARLY_RESTART_ENABLE = 1'b1,
    parameter [0:0] DCACHE_EARLY_RESTART_ENABLE = 1'b0
) (
    // Global clock.
    input  wire        i_clk,
    // Synchronous active-high reset.
    input  wire        i_rst,
    // Instruction fetch goes through a read only instruction memory (imem)
    // port. The port accepts a 32-bit address (e.g. from the program counter)
    // per cycle and sequentially returns a 32-bit instruction word. For
    // projects 6 and 7, this memory has been updated to be more realistic
    // - reads are no longer combinational, and both read and write accesses
    // take multiple cycles to complete.
    //
    // The testbench memory models a fixed, multi cycle memory with partial
    // pipelining. The memory will accept a new request every N cycles by
    // asserting `mem_ready`, and if a request is made, the memory perform
    // the request (read or write) after M cycles, asserting mem_valid to
    // indicate the read data is ready (or the write is complete). Requests
    // are completed in order. The values of N and M are deterministic, but
    // may change between test cases - you must design your CPU to work
    // correctly by looking at `mem_ready` and `mem_valid` rather than
    // hardcoding a latency assumption.
    //
    // Indicates that the memory is ready to accept a new read request.
    input  wire        i_imem_ready,
    // 32-bit read address for the instruction memory. This is expected to be
    // 4 byte aligned - that is, the two LSBs should be zero.
    output wire [31:0] o_imem_raddr,
    // Issue a read request to the memory on this cycle. This should not be
    // asserted if `i_imem_ready` is not asserted.
    output wire        o_imem_ren,
    // Indicates that a valid instruction word is being returned from memory.
    input  wire        i_imem_valid,
    // Instruction word fetched from memory, available sequentially some
    // M cycles after a request (imem_ren) is issued.
    input  wire [31:0] i_imem_rdata,

    // Data memory accesses go through a separate read/write data memory (dmem)
    // that is shared between read (load) and write (stored). The port accepts
    // a 32-bit address, read or write enable, and mask (explained below) each
    // cycle.
    //
    // The timing of the dmem interface is the same as the imem interface. See
    // the documentation above.
    //
    // Indicates that the memory is ready to accept a new read or write request.
    input  wire        i_dmem_ready,
    // Read/write address for the data memory. This should be 32-bit aligned
    // (i.e. the two LSB should be zero). See `o_dmem_mask` for how to perform
    // half-word and byte accesses at unaligned addresses.
    output wire [31:0] o_dmem_addr,
    // When asserted, the memory will perform a read at the aligned address
    // specified by `i_addr` and return the 32-bit word at that address
    // immediately (i.e. combinationally). It is illegal to assert this and
    // `o_dmem_wen` on the same cycle.
    output wire        o_dmem_ren,
    // When asserted, the memory will perform a write to the aligned address
    // `o_dmem_addr`. When asserted, the memory will write the bytes in
    // `o_dmem_wdata` (specified by the mask) to memory at the specified
    // address. It is illegal to assert this and `o_dmem_ren` on the same
    // cycle.
    output wire        o_dmem_wen,
    // The 32-bit word to write to memory when `o_dmem_wen` is asserted. When
    // write enable is asserted, the byte lanes specified by the mask will be
    // written to the memory word at the aligned address at the next rising
    // clock edge. The other byte lanes of the word will be unaffected.
    output wire [31:0] o_dmem_wdata,
    // The dmem interface expects word (32 bit) aligned addresses. However,
    // the processor supports byte and half-word loads and stores at unaligned
    // and 16-bit aligned addresses, respectively. To support this, the access
    // mask specifies which bytes within the 32-bit word are actually read
    // from or written to memory.
    //
    // To perform a half-word read at address 0x00001002, align `o_dmem_addr`
    // to 0x00001000, assert `o_dmem_ren`, and set the mask to 0b1100 to
    // indicate that only the upper two bytes should be read. Only the upper
    // two bytes of `i_dmem_rdata` can be assumed to have valid data; to
    // calculate the final value of the `lh[u]` instruction, shift the rdata
    // word right by 16 bits and sign/zero extend as appropriate.
    //
    // To perform a byte write at address 0x00002003, align `o_dmem_addr` to
    // `0x00002000`, assert `o_dmem_wen`, and set the mask to 0b1000 to
    // indicate that only the upper byte should be written. On the next clock
    // cycle, the upper byte of `o_dmem_wdata` will be written to memory, with
    // the other three bytes of the aligned word unaffected. Remember to shift
    // the value of the `sb` instruction left by 24 bits to place it in the
    // appropriate byte lane.
    output wire [ 3:0] o_dmem_mask,
    // Indicates that a valid data word is being returned from memory.
    input  wire        i_dmem_valid,
    // The 32-bit word read from data memory. When `o_dmem_ren` is asserted,
    // this will immediately reflect the contents of memory at the specified
    // address, for the bytes enabled by the mask. When read enable is not
    // asserted, or for bytes not set in the mask, the value is undefined.
    input  wire [31:0] i_dmem_rdata,
    // The output `retire` interface is used to signal to the testbench that
    // the CPU has completed and retired an instruction. A single cycle
    // implementation will assert this every cycle; however, a pipelined
    // implementation that needs to stall (due to internal hazards or waiting
    // on memory accesses) will not assert the signal on cycles where the
    // instruction in the writeback stage is not retiring.
    //
    // Asserted when an instruction is being retired this cycle. If this is
    // not asserted, the other retire signals are ignored and may be left invalid.
    output wire        o_retire_valid,
    // The 32 bit instruction word of the instrution being retired. This
    // should be the unmodified instruction word fetched from instruction
    // memory.
    output wire [31:0] o_retire_inst,
    // Asserted if the instruction produced a trap, due to an illegal
    // instruction, unaligned data memory access, or unaligned instruction
    // address on a taken branch or jump.
    output wire        o_retire_trap,
    // Asserted if the instruction is an `ebreak` instruction used to halt the
    // processor. This is used for debugging and testing purposes to end
    // a program.
    output wire        o_retire_halt,
    // The first register address read by the instruction being retired. If
    // the instruction does not read from a register (like `lui`), this is
    // don't-care -- the grading testbench doesn't look at it in that case.
    output wire [ 4:0] o_retire_rs1_raddr,
    // The second register address read by the instruction being retired. If
    // the instruction does not read from a second register (like `addi`),
    // this is don't-care -- the grading testbench doesn't look at it in that
    // case.
    output wire [ 4:0] o_retire_rs2_raddr,
    // The first source register data read from the register file (in the
    // decode stage) for the instruction being retired. If rs1 is 5'd0, this
    // should also be 32'd0.
    output wire [31:0] o_retire_rs1_rdata,
    // The second source register data read from the register file (in the
    // decode stage) for the instruction being retired. If rs2 is 5'd0, this
    // should also be 32'd0.
    output wire [31:0] o_retire_rs2_rdata,
    // The destination register address written by the instruction being
    // retired. If the instruction does not write to a register (like `sw`),
    // this should be 5'd0.
    output wire [ 4:0] o_retire_rd_waddr,
    // The destination register data written to the register file in the
    // writeback stage by this instruction. If rd is 5'd0, this field is
    // ignored and can be treated as a don't care.
    output wire [31:0] o_retire_rd_wdata,
    output wire [31:0] o_retire_dmem_addr,
    output wire [ 3:0] o_retire_dmem_mask,
    output wire        o_retire_dmem_ren,
    output wire        o_retire_dmem_wen,
    output wire [31:0] o_retire_dmem_rdata,
    output wire [31:0] o_retire_dmem_wdata,
    // The current program counter of the instruction being retired - i.e.
    // the instruction memory address that the instruction was fetched from.
    output wire [31:0] o_retire_pc,
    // the next program counter after the instruction is retired. For most
    // instructions, this is `o_retire_pc + 4`, but must be the branch or jump
    // target for *taken* branches and jumps.
    output wire [31:0] o_retire_next_pc
);


    // all of le regsters

    // fetch request tracking
    reg        req_pending;       // a request is in flight
    reg        req_discard;       // in-flight response is from a squashed path, drop it
    reg [31:0] req_pc;            // address of the in-flight request
    reg        fetch_buf_valid;    
    reg [31:0] fetch_buf_inst;
    reg [31:0] fetch_buf_pc;
    reg [31:0] req_pred_next;        // guess  in-flight request
    reg [31:0] fetch_buf_pred_next;  // gues with the parked inst
    wire [31:0] pred_next_if;        // where fetch pc_reg (target or pc+4)
    wire [31:0] fetch_pred_next;     // guess coming out of fetch
    wire       send_req;
    wire       valid_resp;

    reg [31:0] pc_reg;
    wire [31:0] fetch_pc, icache_rdata;
    wire icache_busy;

    // IF/ID
    reg [31:0] inst_id, pc_id, pc_plus4_id;
    reg [31:0] pred_next_id;
    reg valid_id;

    // ID
    wire [31:0] rs1_data_id, rs2_data_id, imm_id;
    wire [5:0] imm_format;
    wire [1:0] op1_sel_id, wb_sel_id;
    wire [2:0] opsel_id;
    wire op2_sel_id, sub_id, unsigned_id, arith_id;
    wire is_branch_id, is_jal_id, is_jalr_id;
    wire is_load_id, is_store_id;
    wire mem_read_en_id, mem_wr_en_id, reg_wen_id;
    wire illegal_id, ebreak_id;

    // ID/EX
    reg [31:0] inst_ex, pc_ex, pc_plus4_ex;
    reg [31:0] rs1_data_ex, rs2_data_ex, imm_ex;
    reg [1:0] op1_sel_ex, wb_sel_ex;
    reg [2:0] opsel_ex;
    reg op2_sel_ex, sub_ex, unsigned_ex, arith_ex;
    reg is_load_ex, is_store_ex;
    reg mem_read_en_ex, mem_wr_en_ex, reg_wen_ex;
    reg illegal_ex, ebreak_ex, valid_ex;
    reg [31:0] pred_next_ex;    // what fetch guessed comes after this inst
    wire mispredict_ex;         // guess was wrong, redirect to inst_next_pc_ex

    // branch predictor
    wire        pred_taken_if;
    wire [31:0] pred_target_if;

    // branch unit
    reg is_branch_ex, is_jal_ex, is_jalr_ex;
    wire [31:0] pc_target_ex, inst_next_pc_ex;
    wire [1:0] pc_sel_ex;
    wire target_misaligned_ex;

    // EX
    wire [31:0] rs1_fwd_ex, rs2_fwd_ex;
    wire [31:0] alu_op1, alu_op2, alu_result_ex;
    wire eq_ex, slt_ex;

    // EX/MEM
    reg [31:0] inst_mem, pc_plus4_mem;
    reg [31:0] alu_result_mem, rs2_data_mem;
    reg [1:0] wb_sel_mem;
    reg is_load_mem, is_store_mem;
    reg mem_read_en_mem, mem_wr_en_mem, reg_wen_mem;
    reg target_misaligned_mem, illegal_mem, ebreak_mem;
    reg valid_mem;

    // mem
    wire [31:0] dmem_addr, dmem_wdata;
    wire [3:0] mem_mask;
    wire [31:0] loaded_data_mem, fwd_mem_data;
    wire trap_mem, mem_write_valid, dmem_ren;

    // MEM/WB
    reg [31:0] inst_wb, pc_plus4_wb;
    reg [31:0] alu_result_wb, loaded_data_wb;
    reg [1:0] wb_sel_wb;
    reg reg_wen_wb, trap_wb, valid_wb;

    // WB
    wire [31:0] wb_data;

    // hazard
    wire pc_enable, fetch_redirect, fetch_valid;   // pc_enable is no longer used
    wire ifid_hold, ifid_flush, idex_flush, exmem_flush;
    wire ifid_hold_all;               // hazard hold OR memory-stage stall

    // data memory stall
    reg dmem_sent; // accepted MEM transaction not yet completed
    wire dcache_busy;
    wire dcache_req_accept, dcache_op_complete;
    wire dcache_early_complete;
    wire dcache_req_present;
    wire [31:0] dcache_rdata;
    wire mem_stall;    
    reg txn_outstanding;
    reg txn_is_store;
    reg txn_store_enqueued;
    reg [31:0] txn_pc;
    reg [31:0] txn_inst;
    reg [31:0] txn_addr;

    // forward
    wire [1:0] fwd_a_sel, fwd_b_sel;
    wire link_mem;
    wire rf_wen, dmem_wen;
    // retirement
    reg [31:0] pc_mem, pc_wb;
    reg [31:0] inst_next_pc_mem, inst_next_pc_wb;
    reg [31:0] rs1_data_mem, rs1_data_wb, rs2_data_wb;
    reg ebreak_wb;

    reg [31:0] dmem_addr_wb, dmem_rdata_wb, dmem_wdata_wb;
    reg [3:0] dmem_mask_wb;


    reg dmem_ren_wb, dmem_wen_wb;
    assign rf_wen = valid_wb & reg_wen_wb & ~trap_wb & ~i_rst;
    assign mem_write_valid = valid_mem & mem_wr_en_mem;
    assign dmem_wen = mem_write_valid & ~trap_mem & ~i_rst;
    assign dmem_ren = valid_mem & mem_read_en_mem & ~trap_mem & ~i_rst;
    assign dcache_req_present = dmem_ren | dmem_wen;

    assign mem_stall = dcache_req_present & ~dcache_op_complete;
    assign ifid_hold_all = ifid_hold | mem_stall;

    always @(posedge i_clk) begin
        if (i_rst) begin
            dmem_sent <= 1'b0;
        end else if (dcache_op_complete) begin
            dmem_sent <= 1'b0;
        end else if (dcache_req_accept) begin
            dmem_sent <= 1'b1;
        end
    end

`ifndef SYNTHESIS
    always @(posedge i_clk) begin
        if (i_rst) begin
            txn_outstanding <= 1'b0;
            txn_is_store <= 1'b0;
            txn_store_enqueued <= 1'b0;
            txn_pc <= 32'd0;
            txn_inst <= 32'd0;
            txn_addr <= 32'd0;
        end else begin
            if (dcache_req_accept && txn_outstanding)
                $fatal(1, "D-cache accepted a second processor transaction while one was outstanding");
            if (dcache_op_complete && !(txn_outstanding || dcache_req_accept))
                $fatal(1, "D-cache completed a processor transaction without acceptance");
            if (dcache_op_complete && dcache_busy && !dcache_early_complete)
                $fatal(1, "D-cache reported completion while still busy");
            if (txn_outstanding &&
                (!valid_mem || pc_mem !== txn_pc || inst_mem !== txn_inst ||
                 dmem_addr !== txn_addr))
                $fatal(1, "MEM transaction identity changed before completion");
            if (valid_wb && reg_wen_wb && wb_sel_wb == 2'b01 &&
                !trap_wb && (^loaded_data_wb === 1'bx))
                $fatal(1, "load advanced into WB without valid data");
            if (txn_outstanding && txn_is_store && dcache_op_complete &&
                !(txn_store_enqueued || i_dcache.store_ok))
                $fatal(1, "store completed without write-through FIFO enqueue");
            if (dcache_req_accept && dmem_wen && dcache_op_complete &&
                !i_dcache.store_ok)
                $fatal(1, "same-cycle store completion without FIFO enqueue");

            if (dcache_op_complete) begin
                txn_outstanding <= 1'b0;
                txn_store_enqueued <= 1'b0;
            end else if (dcache_req_accept) begin
                txn_outstanding <= 1'b1;
                txn_is_store <= dmem_wen;
                txn_store_enqueued <= i_dcache.store_ok;
                txn_pc <= pc_mem;
                txn_inst <= inst_mem;
                txn_addr <= dmem_addr;
            end else if (txn_outstanding && i_dcache.store_ok) begin
                txn_store_enqueued <= 1'b1;
            end
        end
    end
`endif

    assign send_req = ~req_pending & ~fetch_buf_valid & fetch_valid;
    assign valid_resp = ~icache_busy & (req_pending | send_req) &
                        ~req_discard & ~ifid_flush;
    assign fetch_pc = req_pending ? req_pc : pc_reg;
    assign pred_next_if    = pred_taken_if ? pred_target_if : pc_reg + 32'd4;
    assign fetch_pred_next = req_pending ? req_pred_next : pred_next_if;

    // A second miss can arrive during an earlier fill. Keep the pending
    // lookup live until it can start; never replay a squashed request.
    wire icache_read = send_req | (EARLY_RESTART_ENABLE & req_pending & ~req_discard & ~ifid_flush);
    cache #(.EARLY_RESTART_ENABLE(EARLY_RESTART_ENABLE)) i_icache (
        .i_clk       (i_clk),
        .i_rst       (i_rst),
        .i_mem_ready (i_imem_ready),
        .o_mem_addr  (o_imem_raddr),
        .o_mem_ren   (o_imem_ren),
        .o_mem_wen   (),
        .o_mem_wdata (),
        .i_mem_rdata (i_imem_rdata),
        .i_mem_valid (i_imem_valid),
        .o_busy      (icache_busy),
        .i_req_addr  (fetch_pc),
        .i_req_ren   (icache_read),
        .i_req_wen   (1'b0),
        .i_req_mask  (4'b1111),
        .i_req_wdata (32'd0),
        .o_res_rdata (icache_rdata)
    );

    // take the redirect when MEM can move, otherwise advance ohow cann a fetch request
    always @(posedge i_clk) begin
        if (i_rst) begin
            pc_reg <= RESET_ADDR;
        end else if (fetch_redirect & ~mem_stall & ~target_misaligned_ex)
             pc_reg <= inst_next_pc_ex;
        else if (send_req) begin
           pc_reg <= pred_next_if;   // follow le predictor

        end
    end

    // Track the outstanding instruction fetch.
    always @(posedge i_clk) begin
        if (i_rst) begin
            req_pending <= 1'b0;
            req_discard <= 1'b0;
            req_pc      <= 32'd0;
            req_pred_next <= 32'd0;
        end else if (send_req & icache_busy) begin
            req_pending <= 1'b1;
            req_discard <= 1'b0;

            req_pc        <= pc_reg;
            req_pred_next <= pred_next_if;
        end else if (~icache_busy & req_pending) begin
            req_pending <= 1'b0;
            req_discard <= 1'b0;
        end else if (ifid_flush & req_pending) begin
            // A redirect can squash a fetch before memory responds.
            req_discard <= 1'b1;
            
        end
    end

    // Buffer the returned instruction while IF/ID is stalled.
    always @(posedge i_clk) begin
        if (i_rst | ifid_flush) begin
            fetch_buf_valid <= 1'b0;
        end else if (valid_resp & ifid_hold_all) begin
            fetch_buf_valid <= 1'b1;

            fetch_buf_inst  <= icache_rdata;
            fetch_buf_pc    <= fetch_pc;
            fetch_buf_pred_next <= fetch_pred_next;
        end else if (~ifid_hold_all) begin
            fetch_buf_valid <= 1'b0;
        end
    end



    //IF/ID
    always @(posedge i_clk) begin
        if (i_rst) begin
            inst_id     <= 32'd0;
            pc_id       <= 32'd0;
            pc_plus4_id <= 32'd0;
            pred_next_id <= 32'd0;

            valid_id    <= 1'b0;
        end else if (ifid_flush) begin
            valid_id    <= 1'b0;
        end else if (~ifid_hold_all) begin
            if (fetch_buf_valid) begin
                valid_id    <= 1'b1;
                inst_id     <= fetch_buf_inst;
                pc_id       <= fetch_buf_pc;
                pc_plus4_id <= fetch_buf_pc + 32'd4;
                pred_next_id <= fetch_buf_pred_next;
            end else begin
                valid_id <= valid_resp;

                if (valid_resp == 1) begin
                    inst_id     <= icache_rdata;
                    pc_id       <= fetch_pc;
                    pc_plus4_id <= fetch_pc + 32'd4;
                    pred_next_id <= fetch_pred_next;
                end
             end
        end
    end

    assign rs1_fwd_ex = fwd_a_sel == 2'b10 ? fwd_mem_data : fwd_a_sel == 2'b01 ? wb_data : rs1_data_ex; 
    assign rs2_fwd_ex = fwd_b_sel == 2'b10 ? fwd_mem_data : fwd_b_sel == 2'b01 ? wb_data : rs2_data_ex; 
    assign fwd_mem_data = link_mem ? pc_plus4_mem : alu_result_mem;

    // ID/EX
    // Keep forwarded operands when EX stalls and WB advances.
    always @(posedge i_clk) begin
        if (i_rst) begin
            inst_ex <= 32'd0;
            pc_ex <= 32'd0;
            pc_plus4_ex <= 32'd0;
            rs1_data_ex <= 32'd0;
            rs2_data_ex <= 32'd0;
            imm_ex <= 32'd0;
            op1_sel_ex <= 2'd0;
            op2_sel_ex <= 1'b0;
            opsel_ex <= 3'd0;
            sub_ex <= 1'b0;
            unsigned_ex <= 1'b0;
            arith_ex <= 1'b0;
            is_branch_ex <= 1'b0;
            is_jal_ex <= 1'b0;
            is_jalr_ex <= 1'b0;
            is_load_ex <= 1'b0;
            is_store_ex <= 1'b0;
            mem_read_en_ex <= 1'b0;
            mem_wr_en_ex <= 1'b0;
            reg_wen_ex <= 1'b0;
            wb_sel_ex <= 2'd0;
            illegal_ex <= 1'b0;
            ebreak_ex <= 1'b0;
            valid_ex <= 1'b0;
            pred_next_ex <= 32'd0;
        end else if (mem_stall) begin
            rs1_data_ex <= rs1_fwd_ex;
            rs2_data_ex <= rs2_fwd_ex;
        end else begin
            if (idex_flush) begin
                valid_ex <= 1'b0;
            end else begin
                valid_ex <= valid_id;
            end

            inst_ex <= inst_id;
            pc_ex <= pc_id;
            pc_plus4_ex <= pc_plus4_id;
            pred_next_ex <= pred_next_id;
            rs1_data_ex <= rs1_data_id;
            rs2_data_ex <= rs2_data_id;
            imm_ex <= imm_id;
            op1_sel_ex <= op1_sel_id;
            op2_sel_ex <= op2_sel_id;
            opsel_ex <= opsel_id;
            sub_ex <= sub_id;
            unsigned_ex <= unsigned_id;
            arith_ex <= arith_id;
            is_branch_ex <= is_branch_id;
            is_jal_ex <= is_jal_id;
            is_jalr_ex <= is_jalr_id;
            is_load_ex <= is_load_id;
            is_store_ex <= is_store_id;
            mem_read_en_ex <= mem_read_en_id;
            mem_wr_en_ex <= mem_wr_en_id;
            reg_wen_ex <= reg_wen_id;
            wb_sel_ex <= wb_sel_id;
            illegal_ex <= illegal_id;
            ebreak_ex <= ebreak_id;
        end
    end

    //EX/MEM
    always @(posedge i_clk) begin
        if (i_rst) begin
            inst_mem <= 32'd0;
            pc_plus4_mem <= 32'd0;
            alu_result_mem <= 32'd0;
            rs2_data_mem <= 32'd0;
            is_load_mem <= 1'b0;
            is_store_mem <= 1'b0;
            mem_read_en_mem <= 1'b0;
            mem_wr_en_mem <= 1'b0;
            reg_wen_mem <= 1'b0;
            wb_sel_mem <= 2'd0;
            target_misaligned_mem <= 1'b0;
            illegal_mem <= 1'b0;
            ebreak_mem <= 1'b0;
            valid_mem <= 1'b0;
        end else if (mem_stall) begin 
            // hold: the load/store stays in MEM till its done
        end else begin
            if (exmem_flush) begin
                valid_mem <= 1'b0;
            end else begin
                valid_mem <= valid_ex;
            end

            inst_mem <= inst_ex;
            pc_plus4_mem <= pc_plus4_ex;
            alu_result_mem <= alu_result_ex;
            rs2_data_mem <= rs2_fwd_ex;
            is_load_mem <= is_load_ex;
            is_store_mem <= is_store_ex;
            mem_read_en_mem <= mem_read_en_ex;
            mem_wr_en_mem <= mem_wr_en_ex;
            reg_wen_mem <= reg_wen_ex;
            wb_sel_mem <= wb_sel_ex;
            target_misaligned_mem <= target_misaligned_ex;
            illegal_mem <= illegal_ex;
            ebreak_mem <= ebreak_ex;
        end
    end

    //MEM/WB
    always @(posedge i_clk) begin
        if (i_rst) begin
            inst_wb <= 32'd0;
            pc_plus4_wb <= 32'd0;
            alu_result_wb <= 32'd0;
            loaded_data_wb <= 32'd0;
            reg_wen_wb <= 1'b0;
            wb_sel_wb <= 2'd0;
            trap_wb <= 1'b0;
            valid_wb <= 1'b0;
        end else if (mem_stall) begin
            valid_wb <= 1'b0;           // bubble while MEM waits
        end else begin
            valid_wb <= valid_mem;
            inst_wb <= inst_mem;
            pc_plus4_wb <= pc_plus4_mem;
            alu_result_wb <= alu_result_mem;
            loaded_data_wb <= loaded_data_mem;    // good on the done cycle
            reg_wen_wb <= reg_wen_mem;
            wb_sel_wb <= wb_sel_mem;
            trap_wb <= trap_mem;
        end
    end

    // retirement
    // EX->MEM copies hold while MEM is stalled; MEM->WB copies happen only
    // when the instruction actually leaves MEM.
    always @(posedge i_clk) begin
        if (i_rst) begin
            pc_mem <= 32'd0;
            pc_wb <= 32'd0;
            inst_next_pc_mem <= 32'd0;
            inst_next_pc_wb <= 32'd0;
            rs1_data_mem <= 32'd0;
            rs1_data_wb <= 32'd0;
            rs2_data_wb <= 32'd0;
            ebreak_wb <= 1'b0;

            dmem_addr_wb <= 32'd0;
            dmem_rdata_wb <= 32'd0;
            dmem_wdata_wb <= 32'd0;
            dmem_mask_wb <= 4'd0;
            dmem_ren_wb <= 1'b0;
            dmem_wen_wb <= 1'b0;
        end else if (!mem_stall) begin

            pc_mem <= pc_ex;
            pc_wb <= pc_mem;

            inst_next_pc_mem <= inst_next_pc_ex;

            inst_next_pc_wb <= inst_next_pc_mem;

            rs1_data_mem <= rs1_fwd_ex;
            rs1_data_wb <= rs1_data_mem;
            rs2_data_wb <= rs2_data_mem;

            ebreak_wb <= ebreak_mem;


            // describe the instruction leaving MEM, not this cycle's request
            dmem_addr_wb <= dmem_addr;
            dmem_rdata_wb <= dcache_rdata;
            dmem_wdata_wb <= dmem_wdata;
            dmem_mask_wb <= mem_mask;
            dmem_ren_wb <= dmem_ren;
            dmem_wen_wb <= dmem_wen;
        end
    end     


    // PC adders
    assign pc_target_ex = pc_ex + imm_ex;


    // control unit instantiation
   control i_cntl (
        .i_rst          (i_rst),
        .i_inst         (inst_id),
        .o_is_load      (is_load_id),
        .o_is_store     (is_store_id),
        .o_is_branch    (is_branch_id),
        .o_is_jal       (is_jal_id),
        .o_is_jalr      (is_jalr_id),
        .o_illegal_inst (illegal_id),
        .o_ebreak       (ebreak_id),
        .o_op1_sel      (op1_sel_id),
        .o_op2_sel      (op2_sel_id),
        .o_opsel        (opsel_id),
        .o_sub          (sub_id),
        .o_unsigned     (unsigned_id),
        .o_arith        (arith_id),
        .o_wb_sel       (wb_sel_id),
        .o_imm_format   (imm_format),
        .o_mem_wr_en    (mem_wr_en_id),
        .o_mem_read_en  (mem_read_en_id),
        .o_reg_wen      (reg_wen_id)
    );

    // register file
    rf #(.BYPASS_EN(1)) i_rf (
        .i_clk       (i_clk),
        .i_rst       (i_rst),
        .i_rs1_raddr (inst_id[19:15]),
        .o_rs1_rdata (rs1_data_id),
        .i_rs2_raddr (inst_id[24:20]),
        .o_rs2_rdata (rs2_data_id),
        .i_rd_wen    (rf_wen),
        .i_rd_waddr  (inst_wb[11:7]),
        .i_rd_wdata  (wb_data)
    );

    // immediate generator
    imm i_imm (
        .i_inst      (inst_id),
        .i_format    (imm_format),
        .o_immediate (imm_id)
    );

    // ALU
    alu i_alu (
        .i_opsel    (opsel_ex),
        .i_sub      (sub_ex),
        .i_unsigned (unsigned_ex),
        .i_arith    (arith_ex),
        .i_op1      (alu_op1),
        .i_op2      (alu_op2),
        .o_result   (alu_result_ex),
        .o_eq       (eq_ex),
        .o_slt      (slt_ex)
    );

    // branch control
    branch i_branch (
        .i_is_branch         (is_branch_ex),
        .i_is_jal            (is_jal_ex),
        .i_is_jalr           (is_jalr_ex),
        .i_funct3            (inst_ex[14:12]),
        .i_eq                (eq_ex),
        .i_slt               (slt_ex),
        .i_next_pc           (inst_next_pc_ex[1:0]),
        .o_pc_sel            (pc_sel_ex),
        .o_target_misaligned (target_misaligned_ex)
    );

    // branch predictor
    bpred i_bpred (
        .i_clk         (i_clk),
        .i_rst         (i_rst),
        .i_fetch_pc    (pc_reg),
        .o_pred_taken  (pred_taken_if),
        .o_pred_target (pred_target_if),
        .i_update      (valid_ex & (is_branch_ex | is_jal_ex | is_jalr_ex) & ~mem_stall & ~target_misaligned_ex),
        .i_update_pc   (pc_ex),
        .i_taken       (pc_sel_ex != 2'b00),
        .i_target      (inst_next_pc_ex)
    );




    // address / mask / store lanes (before memory)
    memory_access i_mem_access (
        .funct3       (inst_mem[14:12]),
        .store_data   (rs2_data_mem),
        .address      (alu_result_mem),
        .aligned_addr (dmem_addr),
        .mask         (mem_mask),
        .data_write   (dmem_wdata)
    );


    assign o_dmem_mask = 4'b1111;

    dcache #(
        .DCACHE_EARLY_RESTART_ENABLE(DCACHE_EARLY_RESTART_ENABLE)
    ) i_dcache (
        .i_clk       (i_clk),
        .i_rst       (i_rst),
        .i_mem_ready (i_dmem_ready),
        .o_mem_addr  (o_dmem_addr),
        .o_mem_ren   (o_dmem_ren),
        .o_mem_wen   (o_dmem_wen),
        .o_mem_wdata (o_dmem_wdata),
        .i_mem_rdata (i_dmem_rdata),
        .i_mem_valid (i_dmem_valid),
        .o_busy      (dcache_busy),
        .o_req_accept(dcache_req_accept),
        .i_req_pending(dmem_sent),
        .o_op_complete(dcache_op_complete),
        .o_early_complete(dcache_early_complete),
        .i_req_addr  (dmem_addr),
        .i_req_ren   (dmem_ren & ~dmem_sent),
        .i_req_wen   (dmem_wen & ~dmem_sent),
        .i_req_mask  (mem_mask),
        .i_req_wdata (dmem_wdata),
        .o_res_rdata (dcache_rdata)
    );

    // for handling reads buddy boy 
    data_loader i_data_ld (
        .read_data   (dcache_rdata),
        .mask        (mem_mask),
        .funct3      (inst_mem[14:12]),
        .loaded_data (loaded_data_mem)
    );

    // Now adding mux logic
    assign alu_op1 = (op1_sel_ex == 2'b00) ? rs1_fwd_ex :
                     (op1_sel_ex == 2'b01) ? pc_ex        :
                                          32'd0;

    assign alu_op2 = op2_sel_ex ? imm_ex : rs2_fwd_ex;

    assign wb_data = (wb_sel_wb == 2'b00) ? alu_result_wb  :
                     (wb_sel_wb == 2'b01) ? loaded_data_wb :
                                         pc_plus4_wb;

    assign inst_next_pc_ex = (pc_sel_ex == 2'b00) ? pc_plus4_ex  :
                            (pc_sel_ex == 2'b01) ? pc_target_ex :
                                                {alu_result_ex[31:1], 1'b0};

    // wrong guess if where we actually go != where fetch went
    assign mispredict_ex = (inst_next_pc_ex != pred_next_ex);
    trap i_trap (
        .i_illegal_inst(illegal_mem),
        .i_target_misaligned(target_misaligned_mem),
        .i_addr_low(alu_result_mem[1:0]),
        .i_funct3(inst_mem[14:12]),
        .i_is_load(is_load_mem),
        .i_is_store(is_store_mem),
        .o_trap(trap_mem)
    );

    hazard i_hazard (
        .i_clk            (i_clk),
        .i_rst            (i_rst),
        .i_inst_id        (inst_id),
        .i_inst_ex        (inst_ex),
        .i_valid_id       (valid_id),
        .i_valid_ex       (valid_ex),
        .i_valid_mem      (valid_mem),
        .i_mem_read_en_ex (mem_read_en_ex),
        .i_trap_mem       (trap_mem),
        .i_ebreak_mem     (ebreak_mem),
        .i_mispredict_ex  (mispredict_ex),
        .o_pc_enable      (pc_enable),
        .o_fetch_redirect (fetch_redirect),
        .o_ifid_hold      (ifid_hold),
        .o_ifid_flush     (ifid_flush),
        .o_idex_flush     (idex_flush),
        .o_exmem_flush    (exmem_flush),
        .o_fetch_valid    (fetch_valid)
    );

    forward i_forward (
        .i_inst_ex        (inst_ex),
        .i_inst_mem       (inst_mem),
        .i_inst_wb        (inst_wb),
        .i_valid_mem      (valid_mem),
        .i_reg_wen_mem    (reg_wen_mem),
        .i_trap_mem       (trap_mem),
        .i_mem_read_en_mem(mem_read_en_mem),
        .i_rf_wen         (rf_wen),
        .i_wb_sel_mem     (wb_sel_mem),
        .o_fwd_a_sel      (fwd_a_sel),
        .o_fwd_b_sel      (fwd_b_sel),
        .o_link_mem       (link_mem)
    );



    //handle retiring signal

    assign o_retire_valid = valid_wb & ~i_rst;
    assign o_retire_inst = inst_wb;
    assign o_retire_trap = trap_wb;
    assign o_retire_halt = ebreak_wb;

    assign o_retire_rs1_raddr = inst_wb[19:15];
    assign o_retire_rs2_raddr = inst_wb[24:20];
    assign o_retire_rs1_rdata = (inst_wb[19:15] == 5'd0) ?
                            32'd0 : rs1_data_wb;
    assign o_retire_rs2_rdata = (inst_wb[24:20] == 5'd0) ?
                            32'd0 : rs2_data_wb;

    assign o_retire_rd_waddr = rf_wen ? inst_wb[11:7] : 5'd0;
    assign o_retire_rd_wdata = wb_data;

    assign o_retire_pc = pc_wb;
    assign o_retire_next_pc = inst_next_pc_wb;

    assign o_retire_dmem_addr = dmem_addr_wb;
    assign o_retire_dmem_mask = dmem_mask_wb;
    assign o_retire_dmem_ren = dmem_ren_wb;
    assign o_retire_dmem_wen = dmem_wen_wb;
    assign o_retire_dmem_rdata = dmem_rdata_wb;
    assign o_retire_dmem_wdata = dmem_wdata_wb;

endmodule

`default_nettype wire

