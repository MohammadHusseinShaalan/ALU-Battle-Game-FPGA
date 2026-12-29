// seg7_dec.v - one decimal digit to a DE2-115 seven-segment display.
// The displays are common anode: a segment lights when its pin is LOW.
// seg[6:0] = {g, f, e, d, c, b, a}.  blank = 1 turns the digit off.
module seg7_dec (
    input  wire [3:0] digit,
    input  wire       blank,
    output reg  [6:0] seg
);
    always @(*) begin
        if (blank)
            seg = 7'b1111111;
        else
            case (digit)
                4'd0:    seg = 7'b1000000;
                4'd1:    seg = 7'b1111001;
                4'd2:    seg = 7'b0100100;
                4'd3:    seg = 7'b0110000;
                4'd4:    seg = 7'b0011001;
                4'd5:    seg = 7'b0010010;
                4'd6:    seg = 7'b0000010;
                4'd7:    seg = 7'b1111000;
                4'd8:    seg = 7'b0000000;
                4'd9:    seg = 7'b0010000;
                default: seg = 7'b0111111;   // "-" for anything above 9
            endcase
    end
endmodule
