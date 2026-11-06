module trap (
    input  wire       i_illegal_inst,
    input  wire       i_target_misaligned,
    input  wire [1:0] i_addr_low,       // alu_result[1:0]
    input  wire [2:0] i_funct3,         // instruction[14:12]
    input  wire       i_is_load,
    input  wire       i_is_store,
    output wire       o_trap
);



    wire mem_int = i_is_load | i_is_store;


    // issue occur when we have

    wire is_half = (i_funct3[1:0] == 2'b01);
    wire is_word = (i_funct3[1:0] == 2'b10);


    // is it misligned? (only matters for loads/stores)
    wire misaligned_op = mem_int & ((is_half & i_addr_low[0]) |
                                    (is_word & (i_addr_low != 2'b00)));

    // invalid load
     wire invalid_load  = i_is_load  & ((i_funct3 == 3'b011) |
                                       (i_funct3 == 3'b110) |
                                       (i_funct3 == 3'b111));
      // invalid_store

    wire invalid_store =  (i_is_store & (i_funct3[2] | (i_funct3 == 3'b011)));


    assign o_trap = i_illegal_inst | i_target_misaligned | misaligned_op |
                    invalid_load | invalid_store;
    

endmodule