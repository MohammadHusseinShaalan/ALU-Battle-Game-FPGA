// uart_baud_gen.v - BLOCK: 16x oversampling baud-rate tick generator for UART RX.
// Generates a one-clock pulse (tick_16x) at 16 * BAUD_RATE from CLOCK_50.
// When enable = 0 (UART receiver idle), the counter stays at 0 so the first
// tick after a start-bit falling edge aligns cleanly with the incoming frame.
module uart_baud_gen #(
    parameter CLK_FREQ  = 50000000,
    parameter BAUD_RATE = 9600
)(
    input  wire clk,
    input  wire rst,
    input  wire enable,
    output reg  tick_16x
);
    // Rounded divisor: 50,000,000 / (9600 * 16) = 325.52 -> 326 (-0.15% error)
    localparam integer DIV     = (CLK_FREQ + (BAUD_RATE * 8)) / (BAUD_RATE * 16);
    localparam [15:0]  DIV_MAX = DIV - 1;

    reg [15:0] cnt;

    initial begin
        cnt      = 16'd0;
        tick_16x = 1'b0;
    end

    always @(posedge clk) begin
        if (rst || !enable) begin
            cnt      <= 16'd0;
            tick_16x <= 1'b0;
        end else if (cnt == DIV_MAX) begin
            cnt      <= 16'd0;
            tick_16x <= 1'b1;
        end else begin
            cnt      <= cnt + 16'd1;
            tick_16x <= 1'b0;
        end
    end
endmodule
