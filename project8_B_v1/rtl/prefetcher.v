
`default_nettype none

// Branch-directed instruction prefetcher (B_v1).
//
//  * A lookahead PC walks the single predicted path (BTB/BHT of `bpred`, via
//    its extra read port), at most one instruction per cycle and at most
//    MAX_LOOKAHEAD instructions ahead of the real fetch PC.
//  * A predicted-taken branch whose 2-bit counter is >= PF_MIN_STATE and whose
//    target line is not cached / being fetched becomes a candidate. The line
//    is refilled word by word into ONE 16-byte prefetch buffer using spare
//    instruction-memory slots.
//  * The icache (cache.v) consults the buffer on a miss: a matching demand
//    merges with the refill (promotion) and may restart early from words that
//    already arrived. A completed, promoted line is installed into the icache
//    by the cache (demand-driven installation only).
//
// Response ownership: the memory has no transaction ids but returns reads in
// order. `inflight` counts accepted-but-unreturned speculative reads; while it
// is non-zero the oldest response belongs to this module (cache.v masks it).
// Speculative requests are only issued while the cache has no refill of its
// own outstanding, so all speculative responses precede any demand response.
module prefetcher #(
    parameter [31:0] RESET_ADDR       = 32'h00000000,
    // Experimental controls (see report section F).
    parameter        LOOKAHEAD_ENABLE = 1'b1,      // 0: prefetcher fully idle
    parameter [3:0]  MAX_LOOKAHEAD    = 4'd12,   // max lookahead distance in instructions (<= 15)
    parameter [1:0]  PF_MIN_STATE     = 2'b11,   // 2'b11: strongly taken only (B_v1); 2'b10: weakly taken too (B_v2)
    parameter        EARLY_RESTART    = 1'b1     // 1: demand may use words before the line completes
) (
    input  wire         i_clk,
    input  wire         i_rst,

    // Lookahead through the branch predictor's extra read port.
    output wire [31:0]  o_la_pc,
    input  wire         i_la_hit,
    input  wire [31:0]  i_la_target,
    input  wire [1:0]   i_la_state,

    // Fetch-side events from the hart.
    input  wire         i_fetch_adv,   // the real fetch PC advanced one predicted step
    input  wire         i_resync,      // redirect or prediction change: restart from i_pc_next
    input  wire [31:0]  i_pc_next,     // next value of the real fetch PC
    input  wire         i_stop,        // fetch stopped (trap / ebreak)

    // Candidate screening against the instruction cache.
    output wire [27:0]  o_probe_line,
    input  wire         i_probe_hit,   // probe line is present in the icache
    input  wire         i_demand_active, // icache refill in progress or starting
    input  wire [27:0]  i_demand_line,

    // Demand lookup (icache request line / word).
    input  wire [27:0]  i_lookup_line,
    input  wire [1:0]   i_lookup_word,
    output wire         o_match,       // buffer holds (or is fetching) the line
    output wire         o_word_ok,     // requested word may be delivered now
    output wire [31:0]  o_word_data,
    input  wire         i_promote,     // a demand merged with the buffer this cycle

    // Demand-driven installation into the icache.
    output wire         o_install_req,
    output wire [27:0]  o_install_line,
    output wire [127:0] o_install_data,
    input  wire         i_install_ack,

    // Instruction memory (request / ready / valid handshake).
    input  wire         i_issue_block, // cache needs the memory port
    input  wire         i_mem_ready,
    output wire         o_mem_ren,
    output wire [31:0]  o_mem_addr,
    input  wire         i_mem_valid,
    input  wire [31:0]  i_mem_rdata,
    output wire         o_resp_owned   // the response arriving now belongs to the prefetcher
);

    // ------------------------------------------------------------------
    // Lookahead state
    // ------------------------------------------------------------------
    reg [31:0] la_pc;        // PC `la_dist` predicted steps ahead of the fetch PC
    reg [3:0]  la_dist;         // lookahead distance in instruction steps
    reg        cand_valid;   // candidate target line awaiting screening
    reg [27:0] cand_line;
    reg        flush_q;      // a resync happened last cycle: screen the buffer

    // ------------------------------------------------------------------
    // Prefetch buffer: exactly one 16-byte line
    // ------------------------------------------------------------------
    reg        buf_valid;    // entry allocated (candidate / refilling / complete)
    reg [27:0] buf_line;     // 16-byte aligned line address >> 4
    reg [3:0]  word_valid;   // per-word validity
    reg [31:0] buf_data [0:3];
    reg        promoted;     // a demand merged with this line
    reg [2:0]  issue_cnt;    // reads accepted by memory for this line (0..4)
    reg [2:0]  inflight;     // accepted, not yet returned (also counts obsolete ones)

    wire complete      = &word_valid;
    wire inflight_zero = (inflight == 3'd0);

    // ------------------------------------------------------------------
    // Lookahead stepping
    // ------------------------------------------------------------------
    wire la_taken = i_la_hit & i_la_state[1];
    wire [31:0] la_next = la_taken ? i_la_target : (la_pc + 32'd4);

    // Only the first predicted-taken branch encountered is a candidate, and
    // only when its counter meets the (configurable) confidence threshold.
    wire la_cand = la_taken & (i_la_state >= PF_MIN_STATE);

    // One step per cycle; paused when the buffer is occupied, when the
    // previous obsolete speculative reads have not drained, or at max distance.
    wire step = LOOKAHEAD_ENABLE & ~i_rst & ~i_stop & ~i_resync & ~flush_q &
                ~buf_valid & ~cand_valid & inflight_zero & (la_dist < MAX_LOOKAHEAD);

    assign o_la_pc = la_pc;

    always @(posedge i_clk) begin
        if (i_rst) begin
            la_pc      <= RESET_ADDR;
            la_dist       <= 4'd0;
            cand_valid <= 1'b0;
            cand_line  <= 28'd0;
        end else begin
            cand_valid <= step & la_cand;
            if (step & la_cand)
                cand_line <= i_la_target[31:4];

            if (i_resync) begin
                la_pc <= i_pc_next;
                la_dist  <= 4'd0;
            end else if (i_fetch_adv & (la_dist == 4'd0)) begin
                // lookahead has no lead: it tracks the real fetch PC
                la_pc <= i_pc_next;
            end else if (step) begin
                la_pc <= la_next;
                la_dist  <= la_dist + 4'd1 - {3'd0, i_fetch_adv};
            end else if (i_fetch_adv) begin
                la_dist  <= la_dist - 4'd1;
            end
        end
    end

    always @(posedge i_clk) begin
        if (i_rst) flush_q <= 1'b0;
        else       flush_q <= i_resync;
    end

    // ------------------------------------------------------------------
    // Candidate screening (cycle after the lookahead step)
    // ------------------------------------------------------------------
    assign o_probe_line = cand_line;

    // Not already cached (probe), not being refilled by the demand path, and
    // the (single) buffer is free. "Already in the buffer" cannot occur:
    // the lookahead is paused while the buffer is occupied.
    wire alloc = cand_valid & ~i_resync & ~i_stop & ~buf_valid & inflight_zero &
                 ~i_probe_hit & ~(i_demand_active & (i_demand_line == cand_line));

    // ------------------------------------------------------------------
    // Demand-side view of the buffer
    // ------------------------------------------------------------------
    assign o_match     = buf_valid & (buf_line == i_lookup_line);
    assign o_word_ok   = EARLY_RESTART ? word_valid[i_lookup_word] : complete;
    assign o_word_data = buf_data[i_lookup_word];

    assign o_install_req  = buf_valid & complete & promoted;
    assign o_install_line = buf_line;
    assign o_install_data = {buf_data[3], buf_data[2], buf_data[1], buf_data[0]};

    // ------------------------------------------------------------------
    // Speculative refill requests (words 0..3 in order)
    // ------------------------------------------------------------------
    wire issue_ok = ~i_rst & buf_valid & ~issue_cnt[2] & ~i_issue_block & ~flush_q &
                    (~i_stop | promoted | i_promote);
    assign o_mem_ren  = issue_ok & i_mem_ready;
    assign o_mem_addr = {buf_line, issue_cnt[1:0], 2'b00};

    // ------------------------------------------------------------------
    // Responses: oldest outstanding response while inflight != 0
    // ------------------------------------------------------------------
    assign o_resp_owned = ~inflight_zero;
    wire resp = i_mem_valid & ~inflight_zero;
    // index of the word this response carries (mod-4 arithmetic is exact)
    wire [1:0] rcv_idx = issue_cnt[1:0] - inflight[1:0];

    always @(posedge i_clk) begin
        if (i_rst)
            inflight <= 3'd0;
        else
            inflight <= inflight + {2'b00, o_mem_ren} - {2'b00, resp};
    end

    // A resync discards the line unless a demand already merged with it or
    // the corrected path wants it. Accepted reads are never cancelled; their
    // responses are drained through `inflight` while buf_valid is low.
    wire abort = flush_q & buf_valid & ~promoted & ~i_promote & (buf_line != la_pc[31:4]);

    always @(posedge i_clk) begin
        if (i_rst) begin
            buf_valid  <= 1'b0;
            buf_line   <= 28'd0;
            word_valid <= 4'd0;
            promoted   <= 1'b0;
            issue_cnt  <= 3'd0;
        end else begin
            if (resp & buf_valid) begin
                buf_data[rcv_idx]   <= i_mem_rdata;
                word_valid[rcv_idx] <= 1'b1;
            end

            if (alloc) begin
                buf_valid  <= 1'b1;
                buf_line   <= cand_line;
                word_valid <= 4'd0;
                promoted   <= 1'b0;
                issue_cnt  <= 3'd0;
            end else begin
                if (o_mem_ren)
                    issue_cnt <= issue_cnt + 3'd1;
                if (i_promote & buf_valid)
                    promoted <= 1'b1;
                if (i_install_ack | abort)
                    buf_valid <= 1'b0;
            end
        end
    end

endmodule

`default_nettype wire
