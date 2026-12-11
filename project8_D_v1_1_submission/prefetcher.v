
// next line prefetcher: on a miss to line X, go grab X+1 into a buffer
// main cache checks le buffer
module prefetcher (
    input  wire         i_clk,
    input  wire         i_rst,
    // main cache missed on this line
    input  wire         i_miss,
    input  wire [27:0]  i_miss_line,
    // lookup on a miss 
    input  wire         i_lookup,
    input  wire [27:0]  i_lookup_line,
    output wire         o_hit,
    output wire [127:0] o_hit_data,
    // store to a prefetched line
    input  wire         i_write,
    input  wire [27:0]  i_write_line,
    // memory sigs
    input  wire         i_mem_grant,
    input  wire         i_mem_ready,
    output wire         o_mem_ren,
    output wire [31:0]  o_mem_addr,
    input  wire [31:0]  i_mem_rdata,
    input  wire         i_mem_valid,
    output wire         o_busy          
);

    assign o_hit      = 1'b0;
    assign o_hit_data = 128'd0;
    assign o_mem_ren  = 1'b0;
    assign o_mem_addr = 32'd0;
    assign o_busy     = 1'b0;

endmodule
