module hazard (
    input  wire        i_clk,
    input  wire        i_rst,

    input  wire [31:0] i_inst_id,
    input  wire [31:0] i_inst_ex,

    input  wire        i_valid_id,
    input  wire        i_valid_ex,
    input  wire        i_valid_mem,

    input  wire        i_mem_read_en_ex,
    input  wire        i_trap_mem,
    input  wire        i_ebreak_mem,
    input  wire        i_mispredict_ex,

    output reg         o_pc_enable,
    output reg         o_fetch_redirect,
    output reg         o_ifid_hold,
    output reg         o_ifid_flush,
    output reg         o_idex_flush,
    output reg         o_exmem_flush,
    output reg         o_fetch_valid,
    output wire        o_fetch_stop    // trap/ebreak seen: fetch is (being) stopped for good
);

    reg fetch_stopped;
    reg uses_rs1, uses_rs2;
    wire stop_mem, redirect_ex, load_use;

    assign stop_mem = i_valid_mem && (i_trap_mem || i_ebreak_mem);
    assign o_fetch_stop = stop_mem | fetch_stopped;
    assign redirect_ex = i_valid_ex && i_mispredict_ex;  // only flush when le guess was wrong

    always @(*) begin
        uses_rs1 = 1'b0;
        uses_rs2 = 1'b0;

        case (i_inst_id[6:0])
            7'b0110011: begin // register ALU
                uses_rs1 = 1'b1;
                uses_rs2 = 1'b1;
            end
            7'b0010011: begin // immediate ALU
                uses_rs1 = 1'b1;
            end
            7'b0000011: begin // load
                uses_rs1 = 1'b1;
            end
            7'b0100011: begin // store
                uses_rs1 = 1'b1;
                uses_rs2 = 1'b1;
            end
            7'b1100011: begin // branch
                uses_rs1 = 1'b1;
                uses_rs2 = 1'b1;
            end
            7'b1100111: begin // JALR
                uses_rs1 = 1'b1;
            end
            default: begin
                uses_rs1 = 1'b0;
                uses_rs2 = 1'b0;
            end
        endcase
    end

    assign load_use = i_valid_id && i_valid_ex &&
                      i_mem_read_en_ex && (i_inst_ex[11:7] != 5'd0) &&
                      ((uses_rs1 && (i_inst_id[19:15] == i_inst_ex[11:7])) ||
                       (uses_rs2 && (i_inst_id[24:20] == i_inst_ex[11:7])));  // load-use hazard detection

    always @(posedge i_clk) begin
        if (i_rst) begin
            fetch_stopped <= 1'b0;
        end else if (stop_mem) begin
            fetch_stopped <= 1'b1;
        end
    end

    always @(*) begin
        o_pc_enable = (i_rst || stop_mem || fetch_stopped) ? 1'b0 : redirect_ex ? 1'b1 : load_use ? 1'b0 : 1'b1;

        o_fetch_redirect = (i_rst || stop_mem || fetch_stopped) ? 1'b0 : redirect_ex;

        o_ifid_hold = (i_rst || stop_mem || fetch_stopped) ? 1'b0 : redirect_ex ? 1'b0 : load_use;

        o_ifid_flush = i_rst || stop_mem || fetch_stopped || redirect_ex;

        o_idex_flush = i_rst || stop_mem || fetch_stopped || redirect_ex || load_use;

        o_exmem_flush = i_rst || stop_mem || fetch_stopped;

        o_fetch_valid = !(i_rst || stop_mem || fetch_stopped || redirect_ex);
    end

endmodule