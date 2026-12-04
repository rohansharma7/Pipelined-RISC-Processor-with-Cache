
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
    input  wire [31:0] i_target      
);

    // 2 bit counter states
    localparam NT  = 2'b00;   
    localparam WNT = 2'b01;   
    localparam WT  = 2'b10;   
    localparam T   = 2'b11;   


    // 16 counters, picked by pc[5:2]
    reg  [1:0] counter [0:15];
    wire [3:0] fetch_idx  = i_fetch_pc[5:2];
    wire [3:0] update_idx = i_update_pc[5:2];

    wire [1:0] curr_count = counter[update_idx];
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
                    counter[e] <= WNT;
                else if (i_update & (update_idx == e))
                    counter[e] <= next_count;
            end
        end
    endgenerate

    // top bit of the counter = guess taken (WT or T)
    wire counter_says_taken = counter[fetch_idx][1];

    // TODO: btb for the target. until then always guess not taken
    assign o_pred_taken  = 1'b0;
    assign o_pred_target = i_fetch_pc + 32'd4;

endmodule