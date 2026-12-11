module data_loader (
    input  wire [31:0] read_data,
    input  wire [3:0]  mask,
    input  wire [2:0]  funct3,
    output reg  [31:0] loaded_data
);

    localparam LB  = 3'b000;
    localparam LH  = 3'b001;
    localparam LW  = 3'b010;
    localparam LBU = 3'b100;
    localparam LHU = 3'b101;

    always @(*) begin
        loaded_data = 32'b0;

        case (funct3)
            LB: begin
                    // we at byte granularity 
                case (mask)
                    4'b0001: loaded_data = {{24{read_data[7]}},  read_data[7:0]};
                    4'b0010: loaded_data = {{24{read_data[15]}}, read_data[15:8]};
                    4'b0100: loaded_data = {{24{read_data[23]}}, read_data[23:16]};
                    4'b1000: loaded_data = {{24{read_data[31]}}, read_data[31:24]};
                    default: loaded_data = 32'b0;
                endcase
            end

            LH: begin
                // can't have in the middle sh or lh 
                case (mask)
                    4'b0011: loaded_data = {{16{read_data[15]}}, read_data[15:0]};
                    4'b1100: loaded_data = {{16{read_data[31]}}, read_data[31:16]};
                    default: loaded_data = 32'b0;
                endcase
            end

            LW: begin
                loaded_data = read_data;
            end

            LBU: begin
                    // byte gran but unsigned
                case (mask)
                    4'b0001: loaded_data = {24'b0, read_data[7:0]};
                    4'b0010: loaded_data = {24'b0, read_data[15:8]};
                    4'b0100: loaded_data = {24'b0, read_data[23:16]};
                    4'b1000: loaded_data = {24'b0, read_data[31:24]};
                    default: loaded_data = 32'b0;
                endcase
            end

            LHU: begin
                case (mask)
                    4'b0011: loaded_data = {16'b0, read_data[15:0]};
                    4'b1100: loaded_data = {16'b0, read_data[31:16]};
                    default: loaded_data = 32'b0;
                endcase
            end

            default: loaded_data = 32'b0;
        endcase
    end

endmodule