`default_nettype none

module cache #(
    // Opt in only on the read-only fetch port. The writable cache stays blocking.
    parameter [0:0] EARLY_RESTART_ENABLE = 1'b0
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

    wire refill_valid = ~i_rst & refill_wait & i_mem_valid;
    wire fill_done = refill_valid & (word_k == 2'd3);
    reg [31:4] refill_line;
    wire [31:4] fill_line = EARLY_RESTART_ENABLE ? refill_line : i_req_addr[31:4];
    wire [S-1:0] fill_set = fill_line[O+S-1:O];
    wire [T-1:0] fill_tag = fill_line[31:O+S];
    wire partial_line = EARLY_RESTART_ENABLE & refill_wait & (refill_line == i_req_addr[31:4]);
    // Ordered replies: words below word_k are in the array. The next one
    // can bypass the array on the very edge that writes it.
    wire incoming = partial_line & refill_valid & (req_word == word_k);
    wire partial_ready = partial_line & (req_word < word_k);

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

    wire hit0 = valid0[req_set] & (tags0[req_set] == req_tag);
    wire hit1 = valid1[req_set] & (tags1[req_set] == req_tag);
    wire hit  = hit0 | hit1;
    wire miss = (i_req_ren | i_req_wen) & ~hit;
    wire victim_set = ~valid0[req_set] ? 1'b0 :
                      ~valid1[req_set] ? 1'b1 : ~mru[req_set];

    always @(posedge i_clk) begin
        if (i_rst) begin
            curr_state <= LOOKUP;
            valid0     <= {DEPTH{1'b0}};
            valid1     <= {DEPTH{1'b0}};
        end else begin
            curr_state <= next_state;


            if (EARLY_RESTART_ENABLE & lookup & miss) begin
                refill_line <= i_req_addr[31:4];
                if (victim_set)
                    valid1[req_set] <= 1'b0;
                else
                    valid0[req_set] <= 1'b0;
            end
            if (fill_done & ~victim_r) begin
                valid0[fill_set] <= 1'b1;
            end

            if (fill_done &  victim_r) begin
                valid1[fill_set] <= 1'b1;
            end
        end
    end

    always @(posedge i_clk) begin
        if (i_rst) begin
            mru <= {DEPTH{1'b0}};
        end else if (EARLY_RESTART_ENABLE & lookup & miss) begin
            mru[req_set] <= victim_set;
        end else if (EARLY_RESTART_ENABLE & refill_wait & i_req_ren & (hit | partial_ready | incoming)) begin
            mru[req_set] <= partial_line ? victim_r : hit1;
        end else if (~EARLY_RESTART_ENABLE & fill_done) begin
            mru[req_set] <= victim_r;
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
                next_state = (miss & (i_req_ren | i_req_wen)) ? REFILL_REQ : (hit & i_req_wen & ~buf_room) ? WRITE_THROUGH : LOOKUP;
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

            if (o_mem_ren) begin
                send_word <= send_word + 2'd1;
            end
        end
    end

    // set the tag once all 4 words are back  
    always @(posedge i_clk) begin
        if (fill_done) begin
            if (victim_r) begin
                tags1[fill_set] <= fill_tag;
            end else begin
                tags0[fill_set] <= fill_tag;
            end

        end
    end

 
    genvar w;
    generate
        for (w = 0; w < D; w = w + 1) begin : loop_fill_words
            always @(posedge i_clk) begin
                // write the refill word or the merged store word 
                if (refill_valid & (word_k == w)) begin
                    if (victim_r) begin
                        datas1[fill_set][w] <= i_mem_rdata;
                    end else begin
                        datas0[fill_set][w] <= i_mem_rdata;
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
    assign o_mem_addr  = buf_pending ? store_buf_addr[buf_head] : {fill_line, send_word, 2'b00};
    assign o_mem_ren   = ~i_rst & refill_req & i_mem_ready & ~buf_pending;
    assign o_mem_wen   = buf_send;
    assign o_mem_wdata = store_buf_data[buf_head];
    assign o_busy = ~i_rst & ((EARLY_RESTART_ENABLE & refill_wait) ?
                    ~(hit | partial_ready | incoming) :
                    (~lookup | miss | (hit & i_req_wen & ~buf_room)));
    wire read_way1 = hit1 | (partial_line & victim_r);
    assign o_res_rdata = incoming ? i_mem_rdata :
                         read_way1 ? datas1[req_set][req_word] : datas0[req_set][req_word];
endmodule

`default_nettype wire
