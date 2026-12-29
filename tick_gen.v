// tick_gen.v - 1 kHz enable pulse (one CLOCK_50 cycle wide) from the 50 MHz clock.
// All slow logic in the design uses this pulse as a clock ENABLE; there is only
// one real clock (CLOCK_50) in the whole project.
// For simulation, override CLKS_PER_MS with a small value to shrink time.
module tick_gen #(
    parameter CLKS_PER_MS = 50000          // 50 MHz / 1 kHz
)(
    input  wire clk,
    output reg  tick_1khz
);
    reg [15:0] cnt;

    initial begin
        cnt       = 16'd0;
        tick_1khz = 1'b0;
    end

    always @(posedge clk) begin
        if (cnt == CLKS_PER_MS - 1) begin
            cnt       <= 16'd0;
            tick_1khz <= 1'b1;
        end else begin
            cnt       <= cnt + 16'd1;
            tick_1khz <= 1'b0;
        end
    end
endmodule
