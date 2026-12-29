// uart_rx.v - BLOCK: 8N1 UART receiver with 2-FF input synchronizer.
// Connects to DE2-115 UART_RXD (PIN_G12 via ZT3232 RS-232 transceiver) or a
// 3.3V USB-to-TTL GPIO pin. Uses 16x oversampling (tick_16x) to verify the
// start bit at its midpoint (tick 7), sample 8 LSB-first data bits at their
// midpoints (every 16 ticks), check the stop bit = 1, and pulse rx_valid for
// one CLOCK_50 cycle.
module uart_rx (
    input  wire       clk,
    input  wire       rst,
    input  wire       rx_raw,
    input  wire       tick_16x,
    output wire       baud_en,
    output reg  [7:0] rx_data,
    output reg        rx_valid
);
    localparam [1:0] S_IDLE  = 2'd0,
                     S_START = 2'd1,
                     S_DATA  = 2'd2,
                     S_STOP  = 2'd3;

    // 2-FF synchronizer + previous sample for start-bit falling-edge detection
    reg rx_s1, rx_s2, rx_prev;
    initial begin
        rx_s1   = 1'b1;
        rx_s2   = 1'b1;
        rx_prev = 1'b1;
    end

    always @(posedge clk) begin
        if (rst) begin
            rx_s1   <= 1'b1;
            rx_s2   <= 1'b1;
            rx_prev <= 1'b1;
        end else begin
            rx_s1   <= rx_raw;
            rx_s2   <= rx_s1;
            rx_prev <= rx_s2;
        end
    end

    wire start_edge = rx_prev & ~rx_s2;

    reg [1:0] state;
    reg [3:0] tick_cnt;
    reg [2:0] bit_idx;
    reg [7:0] shift_reg;

    assign baud_en = (state != S_IDLE);

    initial begin
        state     = S_IDLE;
        tick_cnt  = 4'd0;
        bit_idx   = 3'd0;
        shift_reg = 8'd0;
        rx_data   = 8'd0;
        rx_valid  = 1'b0;
    end

    always @(posedge clk) begin
        rx_valid <= 1'b0;
        if (rst) begin
            state     <= S_IDLE;
            tick_cnt  <= 4'd0;
            bit_idx   <= 3'd0;
            shift_reg <= 8'd0;
            rx_data   <= 8'd0;
        end else begin
            case (state)
                S_IDLE:
                    if (start_edge) begin
                        state    <= S_START;
                        tick_cnt <= 4'd0;
                        bit_idx  <= 3'd0;
                    end

                S_START:
                    if (tick_16x) begin
                        if (tick_cnt == 4'd7) begin
                            if (!rx_s2) begin
                                tick_cnt <= 4'd0;
                                state    <= S_DATA;
                            end else begin
                                state    <= S_IDLE;   // glitch on line, abort
                            end
                        end else begin
                            tick_cnt <= tick_cnt + 4'd1;
                        end
                    end

                S_DATA:
                    if (tick_16x) begin
                        if (tick_cnt == 4'd15) begin
                            tick_cnt  <= 4'd0;
                            shift_reg <= {rx_s2, shift_reg[7:1]};
                            if (bit_idx == 3'd7) begin
                                state <= S_STOP;
                            end else begin
                                bit_idx <= bit_idx + 3'd1;
                            end
                        end else begin
                            tick_cnt <= tick_cnt + 4'd1;
                        end
                    end

                S_STOP:
                    if (tick_16x) begin
                        if (tick_cnt == 4'd15) begin
                            if (rx_s2) begin          // valid stop bit (HIGH)
                                rx_data  <= shift_reg;
                                rx_valid <= 1'b1;
                            end
                            state <= S_IDLE;
                        end else begin
                            tick_cnt <= tick_cnt + 4'd1;
                        end
                    end

                default: state <= S_IDLE;
            endcase
        end
    end
endmodule
