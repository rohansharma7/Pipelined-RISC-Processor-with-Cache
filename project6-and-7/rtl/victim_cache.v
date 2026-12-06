`default_nettype none

// Hold one evicted 16-byte line.
module victim_cache (
    input  wire         i_clk,
    input  wire         i_rst,
    input  wire [27:0]  i_lookup_line,
    output wire         o_hit,
    output wire [127:0] o_hit_data,
    input  wire         i_take,
    input  wire         i_insert,
    input  wire [27:0]  i_insert_line,
    input  wire [127:0] i_insert_data
);
    reg         valid;
    reg [27:0]  line_addr;
    reg [127:0] line_data;

    assign o_hit = valid & (line_addr == i_lookup_line);
    assign o_hit_data = o_hit ? line_data : 128'd0;
    wire take_hit = i_take & o_hit;

    always @(posedge i_clk) begin
        if (i_rst) begin
            valid <= 1'b0;
        end else if (take_hit) begin
            // Returning the buffered line empties the slot. If the main cache
            // evicts a line on this same cycle, let that line go.
            valid <= 1'b0;
        end else if (i_insert) begin
            // Keep the most recent eviction from a backing-memory miss.
            valid <= 1'b1;
            line_addr <= i_insert_line;
            line_data <= i_insert_data;
        end
    end
endmodule

`default_nettype wire
