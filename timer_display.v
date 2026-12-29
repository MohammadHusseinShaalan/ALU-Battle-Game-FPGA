// timer_display.v - BLOCK: seven-segment display 1 (HEX1:HEX0).
// Shows the seconds left (00 to 10) as tens : ones.  blank = 1 turns both
// digits off (used later when no countdown is active).
module timer_display (
    input  wire [3:0] sec_left,
    input  wire       blank,
    output wire [6:0] HEX1,
    output wire [6:0] HEX0
);
    wire       tens = (sec_left >= 4'd10);
    wire [3:0] ones = tens ? (sec_left - 4'd10) : sec_left;

    seg7_dec u_tens (.digit({3'b000, tens}), .blank(blank), .seg(HEX1));
    seg7_dec u_ones (.digit(ones),           .blank(blank), .seg(HEX0));
endmodule
