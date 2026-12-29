// tb_uart_cv.v - ModelSim testbench for UART + CV Neutral-Guard + Input MUX.
// Run in ModelSim:
//   vlib work
//   vlog tb_uart_cv.v uart_baud_gen.v uart_rx.v cv_input.v input_mux.v
//   vsim -c tb_uart_cv -do "run -all; quit"
`timescale 1ns/1ps

module tb_uart_cv;
    localparam integer CLK_PERIOD  = 20;     // 50 MHz
    localparam integer BAUD_RATE   = 9600;
    localparam integer BIT_CLKS    = 50000000 / BAUD_RATE; // 5208 clocks/bit

    reg        clk = 1'b0;
    reg        rst = 1'b1;
    reg        tick_1khz = 1'b0;
    reg        rx_raw = 1'b1;
    reg        sw1 = 1'b1;

    wire       baud_en, tick_16x, rx_valid;
    wire [7:0] rx_data;
    wire       cv_num_pulse, cv_play_pulse, cv_back_pulse, cv_ready;
    wire [3:0] cv_digit;
    wire       out_num_pulse, out_play_pulse, out_back_pulse;
    wire [3:0] out_digit;

    always #(CLK_PERIOD/2) clk = ~clk;

    uart_baud_gen #(.CLK_FREQ(50000000), .BAUD_RATE(BAUD_RATE)) u_baud (
        .clk(clk), .rst(rst), .enable(baud_en), .tick_16x(tick_16x)
    );

    uart_rx u_rx (
        .clk(clk), .rst(rst), .rx_raw(rx_raw), .tick_16x(tick_16x),
        .baud_en(baud_en), .rx_data(rx_data), .rx_valid(rx_valid)
    );

    cv_input #(.CMD_LOCKOUT_MS(2)) u_cv (
        .clk(clk), .tick_1khz(tick_1khz), .rst(rst),
        .rx_data(rx_data), .rx_valid(rx_valid),
        .cv_num_pulse(cv_num_pulse), .cv_play_pulse(cv_play_pulse),
        .cv_back_pulse(cv_back_pulse), .cv_digit(cv_digit), .cv_ready(cv_ready)
    );

    input_mux u_mux (
        .clk(clk), .rst(rst), .cv_en_sw(sw1),
        .ir_num_pulse(1'b0), .ir_play_pulse(1'b0), .ir_back_pulse(1'b0), .ir_digit(4'd0),
        .cv_num_pulse(cv_num_pulse), .cv_play_pulse(cv_play_pulse),
        .cv_back_pulse(cv_back_pulse), .cv_digit(cv_digit),
        .num_pulse(out_num_pulse), .play_pulse(out_play_pulse),
        .back_pulse(out_back_pulse), .digit(out_digit)
    );

    integer num_events = 0;
    integer play_events = 0;
    integer back_events = 0;

    always @(posedge clk) begin
        if (out_num_pulse) begin
            num_events = num_events + 1;
            $display("[%0t] NUM PULSE -> digit=%0d (cv_ready=%b)", $time, out_digit, cv_ready);
        end
        if (out_play_pulse) begin
            play_events = play_events + 1;
            $display("[%0t] PLAY PULSE", $time);
        end
        if (out_back_pulse) begin
            back_events = back_events + 1;
            $display("[%0t] BACK PULSE", $time);
        end
    end

    task send_uart_byte(input [7:0] b);
        integer i;
        begin
            rx_raw = 1'b0; repeat (BIT_CLKS) @(posedge clk);
            for (i = 0; i < 8; i = i + 1) begin
                rx_raw = b[i];
                repeat (BIT_CLKS) @(posedge clk);
            end
            rx_raw = 1'b1; repeat (BIT_CLKS * 2) @(posedge clk);
        end
    endtask

    initial begin
        repeat (10) @(posedge clk);
        rst = 1'b0;
        repeat (10) @(posedge clk);

        // 1. Send '5' -> should register digit 5 and lock until Neutral
        send_uart_byte("5");
        // 2. Send '5' again without Neutral -> MUST be ignored
        send_uart_byte("5");
        // 3. Send 'N' (10 fingers Neutral) -> unlocks, NO digit registered
        send_uart_byte("N");
        // 4. Send '5' again -> now accepted (enters 55!)
        send_uart_byte("5");
        // 5. Send invalid byte 'X' -> ignored
        send_uart_byte("X");
        // 6. Send 'P' -> Play confirm pulse
        send_uart_byte("P");

        repeat (20) @(posedge clk);
        $display("Summary: num_events=%0d (expect 2), play_events=%0d (expect 1)", num_events, play_events);
        if (num_events == 2 && play_events == 1)
            $display("PASS: UART + CV Neutral-Guard verified!");
        else
            $display("FAIL: Unexpected event counts!");
        $finish;
    end
endmodule
