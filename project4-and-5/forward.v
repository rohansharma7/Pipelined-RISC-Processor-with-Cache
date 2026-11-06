module forward (
    input  wire [31:0] i_inst_ex,
    input  wire [31:0] i_inst_mem,
    input  wire [31:0] i_inst_wb,

    input  wire        i_valid_mem,
    input  wire        i_reg_wen_mem,
    input  wire        i_trap_mem,
    input  wire        i_mem_read_en_mem,
    input  wire        i_rf_wen,
    input  wire [1:0]  i_wb_sel_mem,

    output reg  [1:0]  o_fwd_a_sel,
    output reg  [1:0]  o_fwd_b_sel,
    output wire        o_link_mem
);

    assign o_link_mem = (i_wb_sel_mem == 2'b10);

    always @(*) begin
        o_fwd_a_sel = (i_valid_mem && i_reg_wen_mem && !i_trap_mem && !i_mem_read_en_mem && i_inst_mem[11:7] != 5'd0 && i_inst_mem[11:7] == i_inst_ex[19:15]) ? 
                        2'b10 : (i_rf_wen && i_inst_wb[11:7] != 5'd0 && i_inst_wb[11:7] == i_inst_ex[19:15]) ? 
                        2'b01 : 2'b00;

        o_fwd_b_sel = (i_valid_mem && i_reg_wen_mem && !i_trap_mem && !i_mem_read_en_mem && i_inst_mem[11:7] != 5'd0 && i_inst_mem[11:7] == i_inst_ex[24:20]) ? 
                        2'b10 : (i_rf_wen && i_inst_wb[11:7] != 5'd0 && i_inst_wb[11:7] == i_inst_ex[24:20]) ? 
                        2'b01 : 2'b00;
    end

endmodule