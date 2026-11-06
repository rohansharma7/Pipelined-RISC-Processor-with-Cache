module memory_access (
    input  wire [2:0]  funct3,
    input  wire [31:0] store_data,
    input  wire [31:0] address,
    output wire [31:0] aligned_addr,
    output reg  [3:0]  mask,
    output reg  [31:0] data_write
);

    localparam BYTE = 2'b00;
    localparam HALF = 2'b01;
    localparam WORD = 2'b10;

    assign aligned_addr = address & 32'hFFFFFFFC; // align to 4-byte boundary

    always @(*) begin
        mask       = 4'b0000;
        data_write = 32'b0;

    
        case (funct3[1:0])
            BYTE: begin
                mask = {address[1:0] == 2'b11,
                        address[1:0] == 2'b10,
                        address[1:0] == 2'b01,
                        address[1:0] == 2'b00};


                case (address[1:0])
                    2'b00:    data_write = store_data;
                    2'b01:    data_write = {store_data[23:0], 8'b0};
                    2'b10:    data_write = {store_data[15:0], 16'b0};
                    2'b11:    data_write = {store_data[7:0],  24'b0};
                    default: data_write = store_data;
                endcase
            end

            HALF: begin

                mask       = {address[1], address[1], ~address[1], ~address[1]};
                data_write = address[1] ? {store_data[15:0], 16'b0} : store_data;
            end
            WORD: begin
                mask       = 4'b1111;
                data_write = store_data;
            end
            default: begin
                mask       = 4'b0000;
                data_write = 32'b0;
            end
        endcase
    end

endmodule