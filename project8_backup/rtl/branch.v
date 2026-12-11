module branch (
    input  wire        i_is_branch,
    input  wire        i_is_jal,
    input  wire        i_is_jalr,
    input  wire [2:0]  i_funct3,
    input  wire        i_eq,
    input  wire        i_slt,
    input  wire [1:0]  i_next_pc,   // low two bits of the selected next PC
    output wire  [1:0]  o_pc_sel,
    output wire        o_target_misaligned
);

    // next PC must be 4-byte aligned; PC+4 always is, so this only fires on jumps/taken branches
    assign o_target_misaligned = |i_next_pc;


        // ternary operator to select the next PC based on the instruction type and branch conditions
    assign  o_pc_sel = (i_is_jalr) ? 2'b10 :
                   (i_is_jal)  ? 2'b01 :
                   (i_is_branch) ? (((i_funct3 == 3'b000) &&  i_eq)  ||  // beq
                                    ((i_funct3 == 3'b001) && !i_eq)  ||  // bne
                                    ((i_funct3 == 3'b100) &&  i_slt) ||  // blt
                                    ((i_funct3 == 3'b101) && !i_slt) ||  // bge
                                    ((i_funct3 == 3'b110) &&  i_slt) ||  // bltu
                                    ((i_funct3 == 3'b111) && !i_slt)) ? 2'b01 : 2'b00
                   : 2'b00;
    

endmodule