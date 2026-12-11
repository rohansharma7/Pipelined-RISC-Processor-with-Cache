`default_nettype none

// The arithmetic logic unit (ALU) is responsible for performing the core
// calculations of the processor. It takes two 32-bit operands and outputs
// a 32 bit result based on the selection operation - addition, comparison,
// shift, or logical operation. This ALU is a purely combinational block, so
// you should not attempt to add any registers or pipeline it.
module alu (
    // NOTE: Both 3'b010 and 3'b011 are used for set less than operations and
    // your implementation should output the same result for both codes. The
    // reason for this will become clear in project 3.
    //
    // Major operation selection.
    // 3'b000: addition/subtraction if `i_sub` asserted
    // 3'b001: shift left logical
    // 3'b010,
    // 3'b011: set less than/unsigned if `i_unsigned` asserted
    // 3'b100: exclusive or
    // 3'b101: shift right logical/arithmetic if `i_arith` asserted
    // 3'b110: or
    // 3'b111: and
    input  wire [ 2:0] i_opsel,
    // When asserted, addition operations should subtract instead.
    // This is only used for `i_opsel == 3'b000` (addition/subtraction).
    input  wire        i_sub,
    // When asserted, comparison operations should be treated as unsigned.
    // This is used for branch comparisons and set less than unsigned. For
    // b ranch operations, the ALU result is not used, only the comparison
    // results.
    input  wire        i_unsigned,
    // When asserted, right shifts should be treated as arithmetic instead of
    // logical. This is only used for `i_opsel == 3'b101` (shift right).
    input  wire        i_arith,
    // First 32-bit input operand.
    input  wire [31:0] i_op1,
    // Second 32-bit input operand.
    input  wire [31:0] i_op2,
    // 32-bit output result. Any carry out should be ignored.
    output wire [31:0] o_result,
    // Equality result. This is used externally to determine if a branch
    // should be taken.
    output wire        o_eq,
    // Set less than result. This is used externally to determine if a branch
    // should be taken.
    output wire        o_slt
);
    // TODO: Fill in your implementation here.
    reg [31:0] result;
    wire [31:0] l1, l2, l4, l8;
    wire [31:0] r1, r2, r4, r8;
    wire [31:0] shift_left, shift_right;

    always @(*) begin
        case (i_opsel)
            3'b000 : begin
                result = i_sub ? i_op1 - i_op2 : i_op1 + i_op2;
            end
            3'b001 : begin
                result = shift_left;
            end
            3'b010 : begin
                result = {31'd0, o_slt};
            end
            3'b011 : begin
                result = {31'd0, o_slt};
            end
            3'b100 : begin
                result = i_op1 ^ i_op2;
            end
            3'b101 : begin
                result = shift_right;
            end
            3'b110 : begin
                result = i_op1 | i_op2;
            end
            3'b111 : begin
                result = i_op1 & i_op2;
            end
            default : result = 32'd0;
        endcase
    end


    assign o_eq = (i_op1 == i_op2);
    

    assign o_result = result;
    assign o_slt = (i_unsigned || (i_op1[31] == i_op2[31])) ? (i_op1 < i_op2) : i_op1[31];

    assign l1 = i_op2[0] ? (i_op1 << 1) : i_op1;
    assign l2 = i_op2[1] ? (l1 << 2) : l1;
    assign l4 = i_op2[2] ? (l2 << 4) : l2;
    assign l8 = i_op2[3] ? (l4 << 8) : l4;
    assign shift_left = i_op2[4] ? (l8 << 16) : l8;

    assign r1 = i_op2[0] ? {(i_arith ? i_op1[31] : 1'b0), i_op1[31:1]}
            : i_op1;

    assign r2 = i_op2[1] ? {{2{(i_arith ? i_op1[31] : 1'b0)}}, r1[31:2]} : r1;

    assign r4 = i_op2[2] ? {{4{(i_arith ? i_op1[31] : 1'b0)}}, r2[31:4]} : r2;

    assign r8 = i_op2[3] ? {{8{(i_arith ? i_op1[31] : 1'b0)}}, r4[31:8]} : r4;

    assign shift_right = i_op2[4] ? {{16{(i_arith ? i_op1[31] : 1'b0)}}, r8[31:16]} : r8;

endmodule

`default_nettype wire