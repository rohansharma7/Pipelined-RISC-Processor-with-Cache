`default_nettype none

module cache #(
    // Reset value of the prefetch lookahead PC (must match the hart's reset PC).
    parameter [31:0] RESET_ADDR = 32'h00000000
) (
    // Global clock.
    input  wire        i_clk,
    // Synchronous active-high reset.
    input  wire        i_rst,
    // External memory interface. See hart interface for details. This
    // interface is nearly identical to the phase 5 memory interface, with the
    // exception that the byte mask (`o_mem_mask`) has been removed. This is
    // no longer needed as the cache will only access the memory at word
    // granularity, and implement masking internally.
    input  wire        i_mem_ready,
    output wire [31:0] o_mem_addr,
    output wire        o_mem_ren,
    output wire        o_mem_wen,
    output wire [31:0] o_mem_wdata,
    input  wire [31:0] i_mem_rdata,
    input  wire        i_mem_valid,
    // Interface to CPU hart. This is nearly identical to the phase 5 hart memory
    // interface, but includes a stall signal (`o_busy`), and the input/output
    // polarities are swapped for obvious reasons.
    //
    // The CPU should use this as a stall signal for both instruction fetch
    // (IF) and memory (MEM) stages, from the instruction or data cache
    // respectively. If a memory request is made (`i_req_ren` for instruction
    // cache, or either `i_req_ren` or `i_req_wen` for data cache), this
    // should be asserted *combinationally* if the request results in a cache
    // miss.
    //
    // In case of a cache miss, the CPU must stall the respective pipeline
    // stage and deassert ren/wen on subsequent cycles, until the cache
    // deasserts `o_busy` to indicate it has serviced the cache miss. However,
    // the CPU must keep the other request lines constant. For example, the
    // CPU should not change the request address while stalling.
    output wire        o_busy,
    // 32-bit read/write address to access from the cache. This should be
    // 32-bit aligned (i.e. the two LSBs should be zero). See `i_req_mask` for
    // how to perform half-word and byte accesses to unaligned addresses.
    input  wire [31:0] i_req_addr,
    // When asserted, the cache should perform a read at the aligned address
    // specified by `i_req_addr` and return the 32-bit word at that address,
    // either immediately (i.e. combinationally) on a cache hit, or
    // synchronously on a cache miss. It is illegal to assert this and
    // `i_dmem_wen` on the same cycle.
    input  wire        i_req_ren,
    // When asserted, the cache should perform a write at the aligned address
    // specified by `i_req_addr` with the 32-bit word provided in
    // `o_req_wdata` (specified by the mask). This is necessarily synchronous,
    // but may either happen on the next clock edge (on a cache hit) or after
    // multiple cycles of latency (cache miss). As the cache is write-through
    // and write-allocate, writes must be applied to both the cache and
    // underlying memory.
    // It is illegal to assert this and `i_dmem_ren` on the same cycle.
    input  wire        i_req_wen,
    // The memory interface expects word (32 bit) aligned addresses. However,
    // the processor supports byte and half-word loads and stores at unaligned and
    // 16-bit aligned addresses, respectively. To support this, the access
    // mask specifies which bytes within the 32-bit word are actually read
    // from or written to memory.
    input  wire [ 3:0] i_req_mask,
    // The 32-bit word to write to memory, if the request is a write
    // (i_req_wen is asserted). Only the bytes corresponding to set bits in
    // the mask should be written into the cache (and to backing memory).
    input  wire [31:0] i_req_wdata,
    // THe 32-bit data word read from memory on a read request.
    output wire [31:0] o_res_rdata,

    // Branch-directed prefetch interface (see prefetcher.v). Used by the
    // instruction cache only; with i_stop held high no prefetch ever starts
    // and the cache behaves exactly as the plain blocking cache.
    //
    // Lookahead PC and the branch predictor's lookahead read port.
    output wire [31:0] o_la_pc,
    input  wire        i_la_hit,
    input  wire [31:0] i_la_target,
    input  wire [1:0]  i_la_state,
    // The real fetch PC advanced one step (accepted fetch request).
    input  wire        i_fetch_adv,
    // Redirect / predictor change: restart the lookahead from i_pc_next.
    input  wire        i_resync,
    // Next value of the real fetch PC.
    input  wire [31:0] i_pc_next,
    // Fetch has stopped (trap / ebreak).
    input  wire        i_stop
);
    // These parameters are equivalent to those provided in the project
    // 6 specification. Feel free to use them, but hardcoding these numbers
    // rather than using the localparams is also permitted, as long as the
    // same values are used (and consistent with the project specification).
    //
    // 32 sets * 2 ways per set * 16 bytes per way = 1K cache
    localparam O = 4;            // 4 bit offset => 16 byte cache line
    localparam S = 5;            // 5 bit set index => 32 sets
    // ** and / are course-rules-banned (real hardware power/divide
    // operators synthesize poorly); O and S are fixed per the note above,
    // so these are equivalent shift-based constant expressions, not a
    // behavior change.
    localparam DEPTH = 1 << S;   // 32 sets
    localparam W = 2;            // 2 way set associative, NMRU
    localparam T = 32 - O - S;   // 23 bit tag
    localparam D = (1 << O) >> 2; // 16 bytes per line / 4 bytes per word = 4 words per line

    // The following memory arrays model the cache structure. As this is
    // an internal implementation detail, you are *free* to modify these
    // arrays as you please.

    // Backing memory, modeled as two separate ways.
    reg [   31:0] datas0 [DEPTH - 1:0][D - 1:0];
    reg [   31:0] datas1 [DEPTH - 1:0][D - 1:0];
    reg [T - 1:0] tags0  [DEPTH - 1:0];
    reg [T - 1:0] tags1  [DEPTH - 1:0];
    reg [DEPTH-1:0] mru;

    localparam LOOKUP        = 3'd0;
    localparam REFILL_REQ    = 3'd1;
    localparam REFILL_WAIT   = 3'd2;
    localparam WRITE_THROUGH = 3'd3;
    localparam PF_WAIT       = 3'd4;   // demand merged with a prefetch refill, word not here yet

    wire [T-1:0] req_tag  = i_req_addr[31:O+S];    
    wire [S-1:0] req_set  = i_req_addr[O+S-1:O];   
    wire [1:0]   req_word = i_req_addr[O-1:2];    

    // state indicators
    reg lookup;
    reg refill_req;
    reg refill_wait;
    reg write_through;
    reg pf_wait;

    reg [1:0] word_k;      // Next refill word to receive.
    reg [1:0] send_word;   // Next refill word to request.
    reg [2:0] curr_state;
    reg [2:0] next_state;

    reg [DEPTH-1:0] valid0;   
    reg [DEPTH-1:0] valid1;

    reg victim_r;   // way chosen on the miss
    reg write_r;    //write miss

    // Memory responses owned by the prefetcher (accepted before any demand
    // refill request, returned in order) are hidden from the refill logic.
    wire pf_resp_owned;
    wire cache_mem_ren;     // demand refill read request (excludes prefetch reads)
    wire install_ok;        // install the prefetch buffer line into the arrays
    wire [S-1:0] ib_set;
    wire [T-1:0] ib_tag;
    wire ib_victim;
    wire cache_mem_valid = i_mem_valid & ~pf_resp_owned;
    wire refill_valid = ~i_rst & refill_wait & cache_mem_valid;
    wire fill_done = refill_valid & (word_k == 2'd3);

    // store buffer so write hits dont wait on le memory
    reg [31:0] store_buf_addr [0:3];
    reg [31:0] store_buf_data [0:3];
    reg [1:0]  buf_head;
    reg [1:0]  buf_tail;
    reg [2:0]  buf_count;
    wire       buf_pending = (buf_count != 3'd0);
    wire       buf_full    = (buf_count == 3'd4);
    wire       buf_send    = ~i_rst & buf_pending & i_mem_ready;
    wire       buf_room    = ~buf_full | buf_send;
    wire       store_ok;
    wire [31:0] store_word;

    always @(posedge i_clk) begin
        if (i_rst) begin
            curr_state <= LOOKUP;
            valid0     <= {DEPTH{1'b0}};
            valid1     <= {DEPTH{1'b0}};
        end else begin
            curr_state <= next_state;


            if (fill_done & ~victim_r) begin
                valid0[req_set] <= 1'b1;
            end

            if (fill_done &  victim_r) begin
                valid1[req_set] <= 1'b1;
            end

            if (install_ok & ~ib_victim) begin
                valid0[ib_set] <= 1'b1;
            end

            if (install_ok &  ib_victim) begin
                valid1[ib_set] <= 1'b1;
            end
        end
    end

    wire hit0 = valid0[req_set] & (tags0[req_set] == req_tag);
    wire hit1 = valid1[req_set] & (tags1[req_set] == req_tag);

    wire hit  = hit0 | hit1;

    // Prefetch buffer view of the current request.
    wire pf_match, pf_word_ok;
    wire [31:0] pf_word_data;
    // A read miss in the icache whose line is held by (or being fetched into)
    // the prefetch buffer merges with it instead of starting a refill.
    wire use_pf     = i_req_ren & ~hit & pf_match;
    wire pf_hit_now = use_pf & pf_word_ok;    // deliver from the buffer, no stall
    wire pf_wait_now = use_pf & ~pf_word_ok;  // wait in PF_WAIT for the word
    // True miss: needs a demand refill from memory.
    wire miss = (i_req_ren | i_req_wen) & ~hit & ~use_pf;

    // empty way first, else le not mru one
    wire victim_set = ~valid0[req_set] ? 1'b0 :
                ~valid1[req_set] ? 1'b1 :
                ~mru[req_set];

    // Demand-driven installation of a completed, promoted prefetch line.
    // Only when the cache is idle and no demand refill is starting; this
    // keeps it disjoint from the refill/store writes to the arrays.
    wire        pf_install_req;
    wire [27:0] pf_install_line;
    wire [127:0] pf_install_data;
    assign ib_set = pf_install_line[S-1:0];
    assign ib_tag = pf_install_line[27:S];
    assign ib_victim = ~valid0[ib_set] ? 1'b0 :
                       ~valid1[ib_set] ? 1'b1 :
                       ~mru[ib_set];
    assign install_ok = ~i_rst & pf_install_req & lookup & ~miss & ~i_req_wen;

    always @(posedge i_clk) begin
        if (i_rst) begin
            mru <= {DEPTH{1'b0}};
        end else if (fill_done) begin
            mru[req_set] <= victim_r;
        end else if (install_ok) begin
            mru[ib_set] <= ib_victim;
        end else if ((lookup & hit & i_req_ren) | store_ok) begin
            mru[req_set] <= hit1;

        end
    end
    

    always @(*) begin
        lookup        = 1'b0;
        refill_req    = 1'b0;
        refill_wait   = 1'b0;
        write_through = 1'b0;
        pf_wait       = 1'b0;

        next_state = curr_state;

        case (curr_state)
            LOOKUP: begin
                lookup     = 1'b1;
                next_state = miss ? REFILL_REQ : pf_wait_now ? PF_WAIT : (hit & i_req_wen & ~buf_room) ? WRITE_THROUGH : LOOKUP;
            end

            REFILL_REQ: begin
                refill_req = 1'b1;
                refill_wait = 1'b1;
                next_state = (cache_mem_ren & (send_word == 2'd3)) ? REFILL_WAIT : REFILL_REQ;
            end

            REFILL_WAIT: begin
                refill_wait = 1'b1;

                next_state = fill_done ? (write_r ? WRITE_THROUGH : LOOKUP) : REFILL_WAIT;
            end

            WRITE_THROUGH: begin
                write_through = 1'b1;
                next_state = buf_room ? LOOKUP : WRITE_THROUGH;
            end

            PF_WAIT: begin
                pf_wait    = 1'b1;
                next_state = pf_word_ok ? LOOKUP : PF_WAIT;
            end

            default: begin
                next_state = LOOKUP;

            end
        endcase
    end


    // save the way we're filling and if this was a store 
    always @(posedge i_clk) begin
        if (lookup & miss) begin
            victim_r <= victim_set;
            write_r  <= i_req_wen;
        end
    end

    // count requests and replies separately
    always @(posedge i_clk) begin
        if (i_rst | (lookup & miss)) begin
            word_k <= 2'd0;

            send_word <= 2'd0;
        end else begin
            if (refill_valid) begin
                word_k <= word_k + 2'd1;
            end

            if (cache_mem_ren) begin
                send_word <= send_word + 2'd1;
            end
        end
    end

    // set the tag once all 4 words are back (or a prefetch line is installed)
    always @(posedge i_clk) begin
        if (fill_done) begin
            if (victim_r) begin
                tags1[req_set] <= req_tag;
            end else begin
                tags0[req_set] <= req_tag;
            end

        end else if (install_ok) begin
            if (ib_victim) begin
                tags1[ib_set] <= ib_tag;
            end else begin
                tags0[ib_set] <= ib_tag;
            end
        end
    end

 
    genvar w;
    generate
        for (w = 0; w < D; w = w + 1) begin : loop_fill_words
            // word w of the installed prefetch line (constant slice select)
            wire [31:0] ib_word = (w == 0) ? pf_install_data[ 31: 0] :
                                  (w == 1) ? pf_install_data[ 63:32] :
                                  (w == 2) ? pf_install_data[ 95:64] :
                                             pf_install_data[127:96];
            always @(posedge i_clk) begin
                // write the refill word, the installed prefetch word or the merged store word 
                if (refill_valid & (word_k == w)) begin
                    if (victim_r) begin
                        datas1[req_set][w] <= i_mem_rdata;
                    end else begin
                        datas0[req_set][w] <= i_mem_rdata;
                    end
                end else if (install_ok) begin
                    if (ib_victim) begin
                        datas1[ib_set][w] <= ib_word;
                    end else begin
                        datas0[ib_set][w] <= ib_word;
                    end
                end else if (store_ok & (req_word == w)) begin
                    if (hit1) begin
                        datas1[req_set][w] <= store_word;
                    end else begin
                        datas0[req_set][w] <= store_word;
                    end
                end
            end
        end
    endgenerate


    
    assign store_ok   = ~i_rst & buf_room & ((lookup & hit & i_req_wen) | write_through);
    assign store_word = (o_res_rdata & ~{{8{i_req_mask[3]}}, {8{i_req_mask[2]}}, {8{i_req_mask[1]}}, {8{i_req_mask[0]}}}) | (i_req_wdata & {{8{i_req_mask[3]}}, {8{i_req_mask[2]}}, {8{i_req_mask[1]}}, {8{i_req_mask[0]}}});

    // push on a store, pop when le memory takes it
    always @(posedge i_clk) begin
        if (i_rst) begin
            buf_head  <= 2'd0;
            buf_tail  <= 2'd0;
            buf_count <= 3'd0;
        end else begin
            if (store_ok) begin
                store_buf_addr[buf_tail] <= {req_tag, req_set, req_word, 2'b00};
                store_buf_data[buf_tail] <= store_word;
                buf_tail            <= buf_tail + 2'd1;
            end
            if (buf_send) begin
                buf_head <= buf_head + 2'd1;
            end
            buf_count <= buf_count + {2'b00, store_ok} - {2'b00, buf_send};
        end
    end

    // stores go out first, refill only once buffer is empty
    assign cache_mem_ren = ~i_rst & refill_req & i_mem_ready & ~buf_pending;

    // Prefetch refill reads use only otherwise idle memory slots: never while
    // a demand refill / write-through owns the port or is starting, never
    // while stores are queued. Demand therefore always has priority.
    wire        pf_mem_ren;
    wire [31:0] pf_mem_addr;
    wire        pf_issue_block = ~(lookup | pf_wait) | miss | buf_pending;

    assign o_mem_addr  = pf_mem_ren ? pf_mem_addr :
                         buf_pending ? store_buf_addr[buf_head] : {req_tag, req_set, send_word, 2'b00};
    assign o_mem_ren   = cache_mem_ren | pf_mem_ren;
    assign o_mem_wen   = buf_send;
    assign o_mem_wdata = store_buf_data[buf_head];
    assign o_busy = ~i_rst & (lookup ? (miss | pf_wait_now | (hit & i_req_wen & ~buf_room)) :
                              pf_wait ? ~pf_word_ok : 1'b1);
    // cache hit first, otherwise the (already received) prefetch word
    assign o_res_rdata = hit1 ? datas1[req_set][req_word] :
                         hit0 ? datas0[req_set][req_word] : pf_word_data;

    // Candidate screening probe: is the line already in the cache arrays?
    wire [27:0] pf_probe_line;
    wire [S-1:0] probe_set = pf_probe_line[S-1:0];
    wire [T-1:0] probe_tag = pf_probe_line[27:S];
    wire pf_probe_hit = (valid0[probe_set] & (tags0[probe_set] == probe_tag)) |
                        (valid1[probe_set] & (tags1[probe_set] == probe_tag));

    prefetcher #(
        .RESET_ADDR (RESET_ADDR)
    ) i_pf (
        .i_clk           (i_clk),
        .i_rst           (i_rst),
        .o_la_pc         (o_la_pc),
        .i_la_hit        (i_la_hit),
        .i_la_target     (i_la_target),
        .i_la_state      (i_la_state),
        .i_fetch_adv     (i_fetch_adv),
        .i_resync        (i_resync),
        .i_pc_next       (i_pc_next),
        .i_stop          (i_stop),
        .o_probe_line    (pf_probe_line),
        .i_probe_hit     (pf_probe_hit),
        .i_demand_active (~(lookup | pf_wait) | (lookup & miss)),
        .i_demand_line   (i_req_addr[31:O]),
        .i_lookup_line   (i_req_addr[31:O]),
        .i_lookup_word   (req_word),
        .o_match         (pf_match),
        .o_word_ok       (pf_word_ok),
        .o_word_data     (pf_word_data),
        .i_promote       (lookup & use_pf),
        .o_install_req   (pf_install_req),
        .o_install_line  (pf_install_line),
        .o_install_data  (pf_install_data),
        .i_install_ack   (install_ok),
        .i_issue_block   (pf_issue_block),
        .i_mem_ready     (i_mem_ready),
        .o_mem_ren       (pf_mem_ren),
        .o_mem_addr      (pf_mem_addr),
        .i_mem_valid     (i_mem_valid),
        .i_mem_rdata     (i_mem_rdata),
        .o_resp_owned    (pf_resp_owned)
    );
endmodule

`default_nettype wire
