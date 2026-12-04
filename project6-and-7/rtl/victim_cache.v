
// victim cache: holds lines le main cache just kicked out
// checked on a main cache miss, before going to memory
module victim_cache (
    input  wire         i_clk,
    input  wire         i_rst,

    // lookup on a miss (line addr = addr[31:4])
    input  wire         i_lookup,
    input  wire [27:0]  i_lookup_line,
    output wire         o_hit,
    output wire [127:0] o_hit_data,     // all 4 words of le line

    // evicted line coming in from the main cache
    input  wire         i_insert,
    input  wire [27:0]  i_insert_line,
    input  wire [127:0] i_insert_data,

    // store hit a line sitting in here, keep it up to date
    input  wire         i_write,
    input  wire [27:0]  i_write_line,
    input  wire [1:0]   i_write_word,
    input  wire [31:0]  i_write_data
);

    // not implemented yet
    assign o_hit      = 1'b0;
    assign o_hit_data = 128'd0;

endmodule
