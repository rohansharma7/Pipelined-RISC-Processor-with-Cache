`default_nettype none

module prefetcher (
    input  wire        i_clk,
    input  wire        i_rst,
    input  wire        i_start,
    input  wire [27:0] i_target,
    input  wire        i_cancel,
    input  wire        i_consume,
    input  wire        i_grant,
    input  wire        i_resp,
    input  wire [31:0] i_rdata,
    output reg  [27:0] o_line,
    output reg         o_active,
    output reg         o_valid,
    output wire        o_draining,
    output wire        o_send,
    output wire [31:0] o_addr,
    output reg [127:0] o_data
);
    reg [2:0] sent;
    reg [1:0] received;
    reg [2:0] discard;
    assign o_draining = |discard;
    assign o_send = ~i_rst & o_active & ~i_cancel & ~o_draining &
                    ~sent[2] & i_grant;
    assign o_addr = {o_line, sent[1:0], 2'b00};
    wire receive_word = i_resp & ~o_draining & o_active;

    always @(posedge i_clk) begin
        if (i_rst) begin
            o_active <= 1'b0;
            o_valid <= 1'b0;
            sent <= 3'd0;
            received <= 2'd0;
            discard <= 3'd0;
        end else begin
            // Canceled reads precede any newer demand reads on the untagged bus.
            if (o_draining & i_resp)
                discard <= discard - 3'd1;
            else if (i_cancel & ~o_draining)
                discard <= sent - {1'b0, received} - {2'b0, receive_word};

            if (i_start | i_cancel) begin
                o_active <= i_start;
                o_valid <= 1'b0;
                sent <= 3'd0;
                received <= 2'd0;
                if (i_start)
                    o_line <= i_target;
            end else begin
                if (o_send)
                    sent <= sent + 3'd1;
                if (receive_word) begin
                    received <= received + 2'd1;
                    if (received == 2'd3) begin
                        o_active <= 1'b0;
                        o_valid <= 1'b1;
                    end
                end else if (i_consume)
                    o_valid <= 1'b0;
            end
        end
    end

    genvar w;
    generate for (w = 0; w < 4; w = w + 1) begin : buffer_words
        always @(posedge i_clk) begin
            if (receive_word & (received == w))
                o_data[(w << 5) +: 32] <= i_rdata;
        end
    end endgenerate
endmodule

`default_nettype wire
