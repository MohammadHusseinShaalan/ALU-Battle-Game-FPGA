// game_display.v - BLOCK: seven-segment displays HEX2 to HEX7.
//   HEX2        seven-segment display 2: selected operation number 1..4
//   HEX3        current FSM state number (0..8), for testing
//   HEX7..HEX4  the number being entered / the answer / the correct result,
//               leading zeros off
module game_display (
    input  wire [3:0]  state,
    input  wire [1:0]  op_reg,
    input  wire        op_sel,
    input  wire [13:0] disp_value,
    input  wire        disp_blank,
    output wire [6:0]  HEX2, HEX3, HEX4, HEX5, HEX6, HEX7
);
    wire [3:0] d0 =  disp_value         % 10;
    wire [3:0] d1 = (disp_value / 10)   % 10;
    wire [3:0] d2 = (disp_value / 100)  % 10;
    wire [3:0] d3 = (disp_value / 1000) % 10;

    wire b3 = disp_blank || (disp_value < 14'd1000);
    wire b2 = disp_blank || (disp_value < 14'd100);
    wire b1 = disp_blank || (disp_value < 14'd10);

    seg7_dec u_op    (.digit({2'd0, op_reg} + 4'd1), .blank(!op_sel),    .seg(HEX2));
    seg7_dec u_state (.digit(state),                 .blank(1'b0),       .seg(HEX3));
    seg7_dec u_d0    (.digit(d0),                    .blank(disp_blank), .seg(HEX4));
    seg7_dec u_d1    (.digit(d1),                    .blank(b1),         .seg(HEX5));
    seg7_dec u_d2    (.digit(d2),                    .blank(b2),         .seg(HEX6));
    seg7_dec u_d3    (.digit(d3),                    .blank(b3),         .seg(HEX7));
endmodule
