// alu.v - BLOCK: the arithmetic unit of ALU Battle (combinational).
//   op : 0 = addition, 1 = subtraction, 2 = multiplication, 3 = division
//   a, b : the two operands, 0..99
//   result : 14 bits, enough for 99 * 99 = 9801
//   op2_valid : 1 when b is an acceptable second operand for this operation
//       subtraction : a >= b            (no negative result)
//       division    : b != 0 and a divides exactly by b
// An invalid operation never produces a wrong number: result is forced to 0.
module alu (
    input  wire [1:0]  op,
    input  wire [6:0]  a,
    input  wire [6:0]  b,
    output reg  [13:0] result,
    output reg         op2_valid
);
    // never divide by zero, even inside the hardware divider
    wire [6:0] b_safe = (b == 7'd0) ? 7'd1 : b;
    wire [6:0] quot   = a / b_safe;
    wire [6:0] rem    = a % b_safe;

    always @(*) begin
        case (op)
            2'd0: begin                         // addition
                op2_valid = 1'b1;
                result    = a + b;
            end
            2'd1: begin                         // subtraction
                op2_valid = (a >= b);
                result    = op2_valid ? (a - b) : 14'd0;
            end
            2'd2: begin                         // multiplication
                op2_valid = 1'b1;
                result    = a * b;
            end
            default: begin                      // division
                op2_valid = (b != 7'd0) && (rem == 7'd0);
                result    = op2_valid ? {7'd0, quot} : 14'd0;
            end
        endcase
    end
endmodule
