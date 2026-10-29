module hart #(
    // After reset, the program counter (PC) should be initialized to this
    // address and start executing instructions from there.
    parameter RESET_ADDR = 32'h00000000
) (
    // Global clock.
    input  wire        i_clk,
    // Synchronous active-high reset.
    input  wire        i_rst,
    // Instruction fetch goes through a read only instruction memory (imem)
    // port. The port accepts a 32-bit address (e.g. from the program counter)
    // per cycle and combinationally returns a 32-bit instruction word. This
    // is not representative of a realistic memory interface; it has been
    // modeled as more similar to a DFF or SRAM to simplify phase 3. In
    // later phases, you will replace this with a more realistic memory.
    //
    // 32-bit read address for the instruction memory. This is expected to be
    // 4 byte aligned - that is, the two LSBs should be zero.
    output wire [31:0] o_imem_raddr,
    // Instruction word fetched from memory, available on the same cycle.
    input  wire [31:0] i_imem_rdata,
    // Data memory accesses go through a separate read/write data memory (dmem)
    // that is shared between read (load) and write (stored). The port accepts
    // a 32-bit address, read or write enable, and mask (explained below) each
    // cycle. Reads are combinational - values are available immediately after
    // updating the address and asserting read enable. Writes occur on (and
    // are visible at) the next clock edge.
    //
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
    // address on the next rising clock edge. It is illegal to assert this and
    // `o_dmem_ren` on the same cycle.
    output wire        o_dmem_wen,
    // The 32-bit word to write to memory when `o_dmem_wen` is asserted. When
    // write enable is asserted, the byte lanes specified by the mask will be
    // written to the memory word at the aligned address at the next rising
    // clock edge. The other byte lanes of the word will be unaffected.
    output wire [31:0] o_dmem_wdata,
    // The dmem interface expects word (32 bit) aligned addresses. However,
    // the processor supports byte and half-word loads and stores at unaligned and
    // 16-bit aligned addresses, respectively. To support this, the access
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
    // The current program counter of the instruction being retired - i.e.
    // the instruction memory address that the instruction was fetched from.
    output wire [31:0] o_retire_pc,
    // the next program counter after the instruction is retired. For most
    // instructions, this is `o_retire_pc + 4`, but must be the branch or jump
    // target for *taken* branches and jumps.
    output wire [31:0] o_retire_next_pc

`ifdef RISCV_FORMAL
    ,`RVFI_OUTPUTS,
`endif
);

    wire        is_load, is_store;
    wire        is_branch, is_jal, is_jalr;
    wire        illegal_inst, ebreak;

    wire [1:0]  op1_sel;
    wire        op2_sel;
    wire [2:0]  opsel;

    wire        alu_sub, alu_unsigned, alu_arith;
    wire [1:0]  wb_sel;
    wire [5:0]  imm_format;

    wire        mem_wr_en, mem_read_en;
    wire        reg_wen;

    wire [1:0]  pc_sel;
    wire        target_misaligned;
    
    
    wire [31:0] loaded_data;

    // instruction fields / ALU flags / memory
    wire [2:0]  funct3 = i_imem_rdata[14:12];
    wire        alu_eq, alu_slt;      // from ALU
    wire [3:0]  mem_mask;             // from mem_access_cntrl
    wire [31:0] dmem_addr;            // aligned address, from mem_access_cntrl
    wire [31:0] dmem_wdata;           // store data in byte lanes, from mem_access_cntrl


    // mux wires : both 
    wire [31:0] pc;            // PC register output
    wire [31:0] pc_plus4;      // PC + 4
    wire [31:0] pc_target;     // PC + imm 
    wire [31:0] jalr_target;   // {alu_result[31:1], 1'b0}
    wire [31:0] next_pc;       // next PC mux output

    // register data
    wire [31:0] rs1_rdata;         
    wire [31:0] rs2_rdata;     
    wire [31:0] imm;           
    wire [31:0] alu_result;    // main alu results used for R and i instructions

    wire [31:0] alu_op1;
    wire [31:0] alu_op2;
    wire [31:0] wb_data;
    reg [31:0] pc_reg;



    // trap wire

    wire trap;

    // stop / gating (a trapping instruction must not change state)
    wire stop      = trap | ebreak;
    wire pc_enable = ~stop;
    wire rf_wen    = reg_wen   & ~trap;
    wire dmem_wen  = mem_wr_en & ~trap;

    //Adding Program counting logic
    always @(posedge i_clk) begin
        if (i_rst)
            pc_reg <= RESET_ADDR;
        else if (pc_enable)
            pc_reg <= next_pc;
    end
    assign pc = pc_reg;

    // PC adders
    assign pc_plus4  = pc + 32'd4;
    assign pc_target = pc + imm;

    // instruction fetch
    assign o_imem_raddr = pc;

    // control unit instantiation
   control i_cntl (
        .i_rst          (i_rst),
        .i_inst         (i_imem_rdata),
        .o_is_load      (is_load),
        .o_is_store     (is_store),
        .o_is_branch    (is_branch),
        .o_is_jal       (is_jal),
        .o_is_jalr      (is_jalr),
        .o_illegal_inst (illegal_inst),
        .o_ebreak       (ebreak),
        .o_op1_sel      (op1_sel),
        .o_op2_sel      (op2_sel),
        .o_opsel        (opsel),
        .o_sub          (alu_sub),
        .o_unsigned     (alu_unsigned),
        .o_arith        (alu_arith),
        .o_wb_sel       (wb_sel),
        .o_imm_format   (imm_format),
        .o_mem_wr_en    (mem_wr_en),
        .o_mem_read_en  (mem_read_en),
        .o_reg_wen      (reg_wen)
    );

    // register file
    rf #(.BYPASS_EN(0)) i_rf (
        .i_clk       (i_clk),
        .i_rst       (i_rst),
        .i_rs1_raddr (i_imem_rdata[19:15]),
        .o_rs1_rdata (rs1_rdata),
        .i_rs2_raddr (i_imem_rdata[24:20]),
        .o_rs2_rdata (rs2_rdata),
        .i_rd_wen    (rf_wen),
        .i_rd_waddr  (i_imem_rdata[11:7]),
        .i_rd_wdata  (wb_data)
    );

    // immediate generator
    imm i_imm (
        .i_inst      (i_imem_rdata),
        .i_format    (imm_format),
        .o_immediate (imm)
    );

    // ALU
    alu i_alu (
        .i_opsel    (opsel),
        .i_sub      (alu_sub),
        .i_unsigned (alu_unsigned),
        .i_arith    (alu_arith),
        .i_op1      (alu_op1),
        .i_op2      (alu_op2),
        .o_result   (alu_result),
        .o_eq       (alu_eq),
        .o_slt      (alu_slt)
    );

    // branch control
    branch i_branch (
        .i_is_branch         (is_branch),
        .i_is_jal            (is_jal),
        .i_is_jalr           (is_jalr),
        .i_funct3            (funct3),
        .i_eq                (alu_eq),
        .i_slt               (alu_slt),
        .i_next_pc           (next_pc[1:0]),
        .o_pc_sel            (pc_sel),
        .o_target_misaligned (target_misaligned)
    );

    // address / mask / store lanes (before memory)
    memory_access i_mem_access (
        .funct3       (funct3),
        .store_data   (rs2_rdata),
        .address      (alu_result),
        .aligned_addr (dmem_addr),
        .mask         (mem_mask),
        .data_write   (dmem_wdata)
    );

    // data memory interface (memory itself lives in the testbench)
    assign o_dmem_addr  = dmem_addr;
    assign o_dmem_ren   = mem_read_en;
    assign o_dmem_wen   = dmem_wen;
    assign o_dmem_wdata = dmem_wdata;
    assign o_dmem_mask  = mem_mask;
 

    // for handling reads buddy boy 
    data_loader i_data_ld (
        .read_data   (i_dmem_rdata),
        .mask        (mem_mask),
        .funct3      (funct3),
        .loaded_data (loaded_data)
    );


    // Now adding mux logic
    assign jalr_target = {alu_result[31:1], 1'b0};

    assign alu_op1 = (op1_sel == 2'b00) ? rs1_rdata :
                     (op1_sel == 2'b01) ? pc        :
                                          32'd0;

    assign alu_op2 = op2_sel ? imm : rs2_rdata;

    assign wb_data = (wb_sel == 2'b00) ? alu_result  :
                     (wb_sel == 2'b01) ? loaded_data :
                                         pc_plus4;

    assign next_pc = (pc_sel == 2'b00) ? pc_plus4  :
                     (pc_sel == 2'b01) ? pc_target :
                                         jalr_target;

    trap i_trap (
        .i_illegal_inst(illegal_inst),
        .i_target_misaligned(target_misaligned),
        .i_addr_low(alu_result[1:0]),
        .i_funct3(funct3),
        .i_is_load(is_load),
        .i_is_store(is_store),
        .o_trap(trap)
    );



    //handle retiring signal

    assign o_retire_inst      =  i_imem_rdata; // instruction being retired
    assign o_retire_trap      =  trap; // trap signal
    assign o_retire_halt      =  ebreak; // ebreak signal
    assign o_retire_rs1_raddr =  i_imem_rdata[19:15]; // rs1 address;
    assign o_retire_rs2_raddr =  i_imem_rdata[24:20]; // rs2 address;
    assign o_retire_rs1_rdata =  rs1_rdata; 
    assign o_retire_rs2_rdata =  rs2_rdata; 
    assign o_retire_rd_waddr = rf_wen ? i_imem_rdata[11:7] : 5'd0;   // make dependent on rd_waddr 
    assign o_retire_rd_wdata  =  wb_data; // rd data
    assign o_retire_pc        =  pc; 
    assign o_retire_valid     =  1'b1; 
    assign o_retire_next_pc   =  next_pc; // next pc


endmodule

`default_nettype wire