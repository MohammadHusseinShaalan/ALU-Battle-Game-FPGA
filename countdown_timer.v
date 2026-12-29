// countdown_timer.v - seconds countdown used for the 5 s and 10 s timers.
//   start = 1 : load SECONDS and hold there (timer does not run while start = 1)
//   start = 0 : count down one second at a time
//   done      : 1 when the count has reached 0 (the t_5 / t_10 flag of the FSM)
//   sec_left  : seconds remaining, for seven-segment display 1 and the VGA
// The millisecond counter is cleared on start, so the first second is a full
// second no matter when start arrives.
// Power-up value is SECONDS (not 0), so done = 0 at power-up without a reset.
module countdown_timer #(
    parameter SECONDS    = 10,
    parameter MS_PER_SEC = 1000
)(
    input  wire       clk,
    input  wire       tick_1khz,
    input  wire       start,
    output reg  [3:0] sec_left,
    output wire       done
);
    reg [9:0] ms_cnt;

    initial begin
        sec_left = SECONDS;
        ms_cnt   = 10'd0;
    end

    assign done = (sec_left == 4'd0);

    always @(posedge clk) begin
        if (start) begin
            sec_left <= SECONDS;
            ms_cnt   <= 10'd0;
        end else if (tick_1khz && !done) begin
            if (ms_cnt == MS_PER_SEC - 1) begin
                ms_cnt   <= 10'd0;
                sec_left <= sec_left - 4'd1;
            end else begin
                ms_cnt <= ms_cnt + 10'd1;
            end
        end
    end
endmodule
