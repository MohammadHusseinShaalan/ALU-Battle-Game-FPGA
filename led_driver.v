// led_driver.v - BLOCK: outcome LEDs.
//   correct answer            : all green LEDs ON
//   wrong answer or a timeout : all red LEDs ON (game over)
//   during play               : LEDR0 lights after a rejected second operand
module led_driver (
    input  wire        f,          // 1 = game finished
    input  wire [1:0]  outcome,    // 0 victory, 1 wrong, 2 timeout P1, 3 timeout P2
    input  wire        err_flag,
    output wire [8:0]  LEDG,
    output wire [17:0] LEDR
);
    wire win  = f && (outcome == 2'd0);
    wire lose = f && (outcome != 2'd0);

    assign LEDG = {9{win}};
    assign LEDR = lose ? {18{1'b1}} : {17'd0, (!f && err_flag)};
endmodule
