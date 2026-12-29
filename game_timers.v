// game_timers.v - BLOCK: the two countdown timers of the game.
//   start_t5  = 1 : load the 5-second timer  (held at 5 while start_t5 = 1)
//   start_t10 = 1 : load the 10-second timer (held at 10 while start_t10 = 1)
//   t_5, t_10     : done flags, 1 when that timer has reached 0
//   sec_left      : seconds left on the timer that was started most recently,
//                   for seven-segment display 1 and the VGA
// At power-up the 5-second timer is loaded and selected, so the startup
// screen gets its full 5 seconds without a reset.
module game_timers (
    input  wire       clk,
    input  wire       tick_1khz,
    input  wire       start_t5,
    input  wire       start_t10,
    output wire       t_5,
    output wire       t_10,
    output wire [3:0] sec_left
);
    wire [3:0] sec5, sec10;
    reg        sel10;                 // 0 = show the 5 s timer, 1 = show the 10 s timer

    initial sel10 = 1'b0;

    countdown_timer #(.SECONDS(5)) u_t5 (
        .clk(clk), .tick_1khz(tick_1khz),
        .start(start_t5), .sec_left(sec5), .done(t_5)
    );

    countdown_timer #(.SECONDS(10)) u_t10 (
        .clk(clk), .tick_1khz(tick_1khz),
        .start(start_t10), .sec_left(sec10), .done(t_10)
    );

    always @(posedge clk) begin
        if (start_t5)       sel10 <= 1'b0;
        else if (start_t10) sel10 <= 1'b1;
    end

    assign sec_left = sel10 ? sec10 : sec5;
endmodule
