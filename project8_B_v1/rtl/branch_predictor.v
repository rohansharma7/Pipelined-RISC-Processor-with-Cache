
// branch predictor: guess in IF, learn in EX
module bpred (
    input  wire        i_clk,
    input  wire        i_rst,
    input  wire [31:0] i_fetch_pc,
    output wire        o_pred_taken,
    output wire [31:0] o_pred_target,
    input  wire        i_update,
    input  wire [31:0] i_update_pc,
    input  wire        i_taken,
    input  wire [31:0] i_target,

    // Independent speculative lookup (branch-directed prefetch lookahead).
    // Reads the same BTB/BHT storage as the fetch lookup; it never writes.
    // Storage is read combinationally, so a lookup that coincides with an
    // update returns the pre-update (old) entry.
    input  wire [31:0] i_la_pc,
    output wire        o_la_hit,      // valid BTB entry whose tag matches i_la_pc
    output wire [31:0] o_la_target,
    output wire [1:0]  o_la_state,    // 2-bit counter of the indexed entry
    output wire        o_la_taken,    // o_la_hit & counter MSB (same rule as o_pred_taken)

    // High when this cycle's update changes the fetch-time prediction
    // (counter MSB or BTB entry). The lookahead must resynchronize.
    output wire        o_update_changed
);

    // 2 bit counter states
    localparam NT  = 2'b00;
    localparam WNT = 2'b01;
    localparam WT  = 2'b10;
    localparam T   = 2'b11;

    // 16 entries, picked by pc[5:2], tag is le rest of the pc
    wire [3:0]  fetch_idx  = i_fetch_pc[5:2];
    wire [3:0]  update_idx = i_update_pc[5:2];
    wire [25:0] fetch_tag  = i_fetch_pc[31:6];
    wire [25:0] update_tag = i_update_pc[31:6];

    reg  [1:0] bht [0:15];

    wire [1:0] curr_count = bht[update_idx];
    reg  [1:0] next_count;

    always @(*) begin
        case (curr_count)
            NT:      next_count = i_taken ? WNT : NT;
            WNT:     next_count = i_taken ? WT  : NT;
            WT:      next_count = i_taken ? T   : WNT;
            T:       next_count = i_taken ? T   : WT;
            default: next_count = WNT;
        endcase
    end

    // one always block per counter, start everything at weakly not taken
    genvar e;
    generate
        for (e = 0; e < 16; e = e + 1) begin : loop_counters
            always @(posedge i_clk) begin
                if (i_rst)
                    bht[e] <= WNT;
                else if (i_update & (update_idx == e))
                    bht[e] <= next_count;
            end
        end
    endgenerate

    // top bit of the counter = guess taken (WT or T)
    wire counter_says_taken = bht[fetch_idx][1];


    reg [15:0] btb_valid;
    reg [25:0] btb_tag    [0:15];
    reg [31:0] btb_target [0:15];

    // only taken branches/jumps go in, a not taken one just moves its counter
    always @(posedge i_clk) begin
        if (i_rst) begin
            btb_valid <= 16'd0;
        end else if (i_update & i_taken) begin
            btb_valid[update_idx]  <= 1'b1;
            btb_tag[update_idx]    <= update_tag;
            btb_target[update_idx] <= i_target;
        end
    end

    
    wire btb_hit = btb_valid[fetch_idx] & (btb_tag[fetch_idx] == fetch_tag);

    assign o_pred_taken  = btb_hit & counter_says_taken;
    assign o_pred_target = btb_target[fetch_idx];

    // lookahead read port
    wire [3:0] la_idx = i_la_pc[5:2];
    assign o_la_hit    = btb_valid[la_idx] & (btb_tag[la_idx] == i_la_pc[31:6]);
    assign o_la_target = btb_target[la_idx];
    assign o_la_state  = bht[la_idx];
    assign o_la_taken  = o_la_hit & o_la_state[1];

    // does the pending update alter what a later fetch lookup would predict?
    wire btb_entry_changes = i_taken & (~btb_valid[update_idx] |
                                        (btb_tag[update_idx]    != update_tag) |
                                        (btb_target[update_idx] != i_target));
    assign o_update_changed = i_update & ((curr_count[1] != next_count[1]) | btb_entry_changes);

endmodule
