module hazard (
    // IF/ID (decode)
    input  wire [4:0] rs1_if,
    input  wire [4:0] rs2_if,
    input  wire [4:0] rd_dec,
    input  wire       reg_wen_dec,
    // ID/EX
    input  wire [4:0] rs1_id,
    input  wire [4:0] rs2_id,
    input  wire [4:0] rd_id_reg,
    input  wire       reg_wen_id,
    input  wire       memrd_en_id,
    input  wire       memwr_en_id,
    // EX/MEM
    input  wire [4:0] rs1_ex,
    input  wire [4:0] rs2_ex,
    input  wire [4:0] rd_ex_reg,
    input  wire       reg_wen_ex,
    input  wire       memrd_en_ex,
    input  wire       memwr_en_ex,

    //output
    output wire       stall
);

    /// hw is a stall   id     
 wire haz_ex  = reg_wen_id && (rd_id_reg != 0) &&
               ((rd_id_reg == rs1_if) || (rd_id_reg == rs2_if));

    //use ex/mem regs as comp
 wire haz_mem = (rd_id_reg != 0) && memrd_en_id 
         && ((rd_id_reg == rs1_ex) || (rd_id_reg == rs2_ex));
            


 assign stall = haz_ex || haz_mem;
    

endmodule