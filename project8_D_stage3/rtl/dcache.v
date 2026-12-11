`default_nettype none

module dcache #(
    parameter [0:0] DCACHE_EARLY_RESTART_ENABLE = 1'b0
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
    // Request acceptance is sampled on the active clock edge. A pending
    // request remains owned by the hart until o_op_complete is asserted.
    output wire        o_req_accept,
    input  wire        i_req_pending,
    output wire        o_op_complete,
    output wire        o_early_complete,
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
    output wire [31:0] o_res_rdata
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

    localparam LOOKUP        = 2'd0;
    localparam REFILL_REQ    = 2'd1;
    localparam REFILL_WAIT   = 2'd2;
    localparam WRITE_THROUGH = 2'd3;

    wire [T-1:0] req_tag  = i_req_addr[31:O+S];    
    wire [S-1:0] req_set  = i_req_addr[O+S-1:O];   
    wire [1:0]   req_word = i_req_addr[O-1:2];    

    // state indicators
    reg lookup;
    reg refill_req;
    reg refill_wait;
    reg write_through;

    reg [1:0] word_k;      // Next refill word to receive.
    reg [1:0] send_word;   // Next refill word to request.
    reg [1:0] curr_state;
    reg [1:0] next_state;

    reg [DEPTH-1:0] valid0;   
    reg [DEPTH-1:0] valid1;

    reg victim_r;   // way chosen on the miss
    reg write_r;    //write miss
    reg [31:4] refill_line;
    reg [1:0] refill_word;
    reg early_done;

    wire refill_valid = ~i_rst & refill_wait & i_mem_valid;
    wire fill_done = refill_valid & (word_k == 2'd3);
    wire early_load_complete = DCACHE_EARLY_RESTART_ENABLE & refill_valid &
                               i_req_pending & ~write_r & ~early_done &
                               (word_k == refill_word);
    wire install_line;
    wire install_way;
    wire [S-1:0] refill_set = refill_line[O+S-1:O];
    wire [T-1:0] refill_tag = refill_line[31:O+S];
    wire [S-1:0] install_set;
    wire [T-1:0] install_tag;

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
            refill_line <= 28'd0;
            refill_word <= 2'd0;
            early_done <= 1'b0;
        end else begin
            curr_state <= next_state;

            if (start_refill) begin
                refill_line <= i_req_addr[31:4];
                refill_word <= req_word;
            end

            if (start_refill | o_req_accept) begin
                early_done <= 1'b0;
            end else if (early_load_complete) begin
                early_done <= 1'b1;
            end

            if (DCACHE_EARLY_RESTART_ENABLE & start_refill) begin
                if (victim_set)
                    valid1[req_set] <= 1'b0;
                else
                    valid0[req_set] <= 1'b0;
            end

            if (install_line & ~install_way) begin
                valid0[install_set] <= 1'b1;
            end

            if (install_line & install_way) begin
                valid1[install_set] <= 1'b1;
            end
        end
    end

    wire hit0 = valid0[req_set] & (tags0[req_set] == req_tag);
    wire hit1 = valid1[req_set] & (tags1[req_set] == req_tag);

    wire hit  = hit0 | hit1;
    wire miss = (i_req_ren | i_req_wen) & ~hit;

    // empty way first, else le not mru one
    wire victim_set = ~valid0[req_set] ? 1'b0 :
                ~valid1[req_set] ? 1'b1 :
                ~mru[req_set];

    wire start_miss = ~i_rst & lookup & miss;
    wire victim_hit;
    wire [127:0] victim_data;
    wire victim_restore = start_miss & victim_hit;
    wire start_refill = start_miss & ~victim_hit;

    assign install_line = fill_done | victim_restore;
    assign install_way = victim_restore ? victim_set : victim_r;
    assign install_set = victim_restore ? req_set : refill_set;
    assign install_tag = victim_restore ? req_tag : refill_tag;

    wire evicted_valid = victim_set ? valid1[req_set] : valid0[req_set];
    wire [T-1:0] evicted_tag = victim_set ? tags1[req_set] : tags0[req_set];
    wire [127:0] evicted_data = victim_set ?
        {datas1[req_set][3], datas1[req_set][2], datas1[req_set][1], datas1[req_set][0]} :
        {datas0[req_set][3], datas0[req_set][2], datas0[req_set][1], datas0[req_set][0]};

    // Save the selected way before the incoming line overwrites it.
    victim_cache i_victim (
        .i_clk         (i_clk),
        .i_rst         (i_rst),
        .i_lookup_line ({req_tag, req_set}),
        .o_hit         (victim_hit),
        .o_hit_data    (victim_data),
        .i_take        (start_miss),
        .i_insert      (start_miss & evicted_valid),
        .i_insert_line ({evicted_tag, req_set}),
        .i_insert_data (evicted_data)
    );

    always @(posedge i_clk) begin
        if (i_rst) begin
            mru <= {DEPTH{1'b0}};
        end else if (install_line) begin
            mru[install_set] <= install_way;
        end else if ((lookup & hit & i_req_ren) | store_ok) begin
            mru[req_set] <= hit1;
        end
    end
    

    always @(*) begin
        lookup        = 1'b0;
        refill_req    = 1'b0;
        refill_wait   = 1'b0;
        write_through = 1'b0;

        next_state = curr_state;

        case (curr_state)
            LOOKUP: begin
                lookup     = 1'b1;
                // Refill on a miss in both caches. A victim-hit store still
                // goes through the write-through queue.
                next_state =
                    (miss & ~victim_hit) ? REFILL_REQ :
                    (i_req_wen & ((miss & victim_hit) | (hit & ~buf_room))) ? WRITE_THROUGH :
                    LOOKUP;
            end

            REFILL_REQ: begin
                refill_req = 1'b1;
                refill_wait = 1'b1;
                next_state = (o_mem_ren & (send_word == 2'd3)) ? REFILL_WAIT : REFILL_REQ;
            end

            REFILL_WAIT: begin
                refill_wait = 1'b1;

                next_state = fill_done ? (write_r ? WRITE_THROUGH : LOOKUP) : REFILL_WAIT;
            end

            WRITE_THROUGH: begin
                write_through = 1'b1;
                next_state = buf_room ? LOOKUP : WRITE_THROUGH;
            end

            default: begin
                next_state = LOOKUP;

            end
        endcase
    end


    // save the way we're filling and if this was a store 
    always @(posedge i_clk) begin
        if (i_rst) begin
            victim_r <= 1'b0;
        end else if (start_refill) begin
            victim_r <= victim_set;
        end
        if (lookup & miss) begin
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

            if (o_mem_ren) begin
                send_word <= send_word + 2'd1;
            end
        end
    end

    // Install the tag when the full line is ready from either source.
    always @(posedge i_clk) begin
        if (install_line) begin
            if (install_way) begin
                tags1[install_set] <= install_tag;
            end else begin
                tags0[install_set] <= install_tag;
            end
        end
    end

 
    genvar w;
    generate
        for (w = 0; w < D; w = w + 1) begin : loop_fill_words
            localparam LINE_WORD_BIT = w << 5;
            wire [31:0] fill_word = victim_restore ?
                victim_data[LINE_WORD_BIT +: 32] : i_mem_rdata;

            always @(posedge i_clk) begin
                if (victim_restore | (refill_valid & (word_k == w))) begin
                    if (install_way) begin
                        datas1[install_set][w] <= fill_word;
                    end else begin
                        datas0[install_set][w] <= fill_word;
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
    assign o_mem_addr  = buf_pending ? store_buf_addr[buf_head] :
                         {refill_line, send_word, 2'b00};
    assign o_mem_ren   = ~i_rst & refill_req & i_mem_ready & ~buf_pending;
    assign o_mem_wen   = buf_send;
    assign o_mem_wdata = store_buf_data[buf_head];
    assign o_busy = ~i_rst & (~lookup | miss | (hit & i_req_wen & ~buf_room));
    assign o_req_accept = ~i_rst & lookup & ~i_req_pending &
                          (i_req_ren | i_req_wen);
    assign o_early_complete = early_load_complete;
    assign o_op_complete = (~i_rst & lookup & (i_req_pending | i_req_ren | i_req_wen) &
                            ~o_busy & ~(i_req_pending & early_done)) |
                           early_load_complete;
    assign o_res_rdata = early_load_complete ? i_mem_rdata :
                         hit1 ? datas1[req_set][req_word] : datas0[req_set][req_word];

`ifndef SYNTHESIS
    reg refill_assert_active;
    reg [31:4] refill_assert_line;
    reg [1:0] refill_assert_word;

    always @(posedge i_clk) begin
        if (i_rst) begin
            refill_assert_active <= 1'b0;
            refill_assert_line <= 28'd0;
            refill_assert_word <= 2'd0;
        end else begin
            if (start_refill) begin
                if (refill_assert_active)
                    $fatal(1, "new refill started before the active refill completed");
                refill_assert_active <= 1'b1;
                refill_assert_line <= i_req_addr[31:4];
                refill_assert_word <= 2'd0;
            end
            if (o_mem_ren &&
                (o_mem_addr[31:4] !== refill_line ||
                 o_mem_addr[3:2] !== send_word))
                $fatal(1, "accepted refill read used the wrong refill identity");
            if (refill_valid) begin
                if (!refill_assert_active ||
                    refill_line !== refill_assert_line ||
                    word_k !== refill_assert_word)
                    $fatal(1, "refill response did not match active ordered refill");
                if (refill_assert_word == 2'd3)
                    refill_assert_active <= 1'b0;
                else
                    refill_assert_word <= refill_assert_word + 2'd1;
            end
            if (early_load_complete && (!refill_assert_active ||
                refill_line !== refill_assert_line))
                $fatal(1, "early load response did not match the active refill identity");
        end
    end
`endif

endmodule

`default_nettype wire
