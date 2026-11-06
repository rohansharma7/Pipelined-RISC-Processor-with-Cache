module control (
    input  wire        i_rst,
    input  wire [31:0] i_inst,
    output reg         o_is_load,
    output reg         o_is_store,
    output reg         o_is_branch,
    output reg         o_is_jal,
    output reg         o_is_jalr,
    output reg         o_illegal_inst,
    output reg         o_ebreak,
    output reg  [1:0]  o_op1_sel,
    output reg         o_op2_sel,
    output reg  [2:0]  o_opsel,
    output reg         o_sub,
    output reg         o_unsigned,
    output reg         o_arith,
    output reg  [1:0]  o_wb_sel,
    output reg  [5:0]  o_imm_format,
    output reg         o_mem_wr_en,
    output reg         o_mem_read_en,
    output reg         o_reg_wen
);


  // all opcodes
    localparam LUI    = 7'b0110111;
    localparam AUIPC  = 7'b0010111;
    localparam JAL    = 7'b1101111;
    localparam JALR   = 7'b1100111;
    localparam BRANCH = 7'b1100011;
    localparam LOAD   = 7'b0000011;
    localparam STORE  = 7'b0100011;
    localparam IMM    = 7'b0010011;
    localparam REG    = 7'b0110011;
    localparam SYS =  7'h73;     // looked this up

    localparam EBREAK_INST = 32'h00100073;  // le e-break



    wire [6:0] opcode = i_inst[6:0];
    wire [2:0]  funct3 =  i_inst[14:12];
    wire [6:0]  funct7 =  i_inst[31:25];

    always @(*) begin
        o_is_load = 1'b0;
        o_is_store = 1'b0;
        o_is_branch   = 1'b0;
        o_is_jal      = 1'b0;
        o_is_jalr     = 1'b0;
        o_illegal_inst = 1'b0;
        o_ebreak = 1'b0;
        o_op1_sel     = 2'b00;    // rs1
        o_op2_sel     = 1'b0;     // rs2
        o_opsel       = 3'b000;   // add
        o_sub         = 1'b0;
        o_unsigned    = 1'b0;
        o_arith       = 1'b0;
        o_wb_sel      = 2'b00;    // ALU result
        o_imm_format  = 6'b000000;
        o_mem_wr_en   = 1'b0;
        o_mem_read_en = 1'b0;
        o_reg_wen     = 1'b0;


        case (opcode)


            REG: begin
                o_reg_wen  = 1'b1;
                o_opsel    = funct3;
                o_sub      = funct7[5] & (funct3 == 3'b000); 
                o_arith    = funct7[5] & (funct3 == 3'b101);   
                o_unsigned = (funct3 == 3'b011);
                o_illegal_inst = !((funct7 == 7'b0000000) || ((funct7 == 7'b0100000) && ((funct3 == 3'b000) || (funct3 == 3'b101))));       
            end

            IMM: begin

                o_reg_wen = 1'b1;
                o_op2_sel    = 1'b1;      
                o_imm_format =  6'd2;
                o_opsel    = funct3;
                o_arith = (funct7 == 7'b0100000) & (funct3 == 3'b101);
                o_unsigned =  (funct3 == 3'b011);
                case (funct3)
                    3'b001: o_illegal_inst = (funct7 != 7'b0000000);
                    3'b101: o_illegal_inst = (funct7 != 7'b0000000) && (funct7 != 7'b0100000);
                    default: o_illegal_inst = 1'b0;
                endcase
            end

            LUI: begin
                o_reg_wen =1'b1;
                o_op2_sel    = 1'b1;     
                o_op1_sel    = 2'b10;
                o_imm_format =  6'd16;
                o_opsel    = 3'b000;

            end

            AUIPC: begin
                o_reg_wen =1'b1;
                o_op1_sel  = 2'b01;
                o_imm_format =  6'd16;   
                o_op2_sel    = 1'b1;     
                o_opsel    = 3'b000;
            end


            BRANCH: begin
                o_is_branch  = 1'b1;
                o_imm_format = 6'd8;   
                o_unsigned   = funct3[1];
                o_illegal_inst = (funct3 == 3'b010) | (funct3 == 3'b011); //cuz  not legal
            end


            JAL: begin
                o_is_jal     = 1'b1;
                o_imm_format = 6'd32;   
                o_reg_wen    = 1'b1;
                o_wb_sel     = 2'b10;
            end

            JALR: begin
                o_is_jalr    = 1'b1;
                o_imm_format = 6'd2;   
                o_reg_wen    = 1'b1;
                o_wb_sel     = 2'b10;
                o_op2_sel    = 1'b1;
                o_illegal_inst = (funct3 != 3'b000);  
            end

            LOAD: begin
                
                o_imm_format =  6'd2;    // I-type
                o_op2_sel    =  1'b1;    // address = rs1 + imm
                o_wb_sel     =  2'b01;   
                o_reg_wen = 1'b1;
                o_mem_read_en =  1'b1;
                o_is_load =  1'b1;
            end

            STORE: begin
                o_imm_format =  6'd4;    // S-type 
                o_op2_sel    =  1'b1;    
                o_mem_wr_en = 1'b1;
                o_is_store =  1'b1;
            end

            SYS: begin
                o_ebreak       = (i_inst == EBREAK_INST);
                o_illegal_inst = (i_inst != EBREAK_INST);   // ecall etc. not supported
            end
            default: begin
                o_illegal_inst =  1'b1;
                // illegal opcode
            end
        endcase
    end

endmodule