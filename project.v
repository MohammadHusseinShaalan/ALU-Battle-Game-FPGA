// PROJECT.v - top-level entity (Verilog version used while building and testing).
// It only instantiates the blocks and inverts the active-low KEY, so it maps
// one-to-one onto the final block diagram at the end.
//
// STEP 3 + CV HARDWARE COMM + PIANO BOOST:
//   Full ALU Battle game on 7-segments, LEDs, LCD, and VGA (640x480 racing theme),
//   combining Laptop Computer-Vision UART hand input and Piano & Speaker boost.
//   KEY0 = reset / play again        SW0 = start switch
//   SW1  = 0: IR Remote only         SW1 = 1: Laptop Hand-CV UART + IR Remote
//   UART_RXD (PIN_G12, 9600 8N1) = serial input from laptop hand_tracker_fpga.py
//   Remote / Hand CV: 0-9 digits, 10 fingers = Neutral (ready), Play = confirm,
//                     Return / Backspace = delete last digit
//   HEX1:HEX0 = active countdown     HEX2 = operation number
//   HEX3 = FSM state number          HEX7..HEX4 = number entered / result
//   LEDG all ON = correct            LEDR all ON = wrong answer or timeout
//   LEDR0 during play = second operand rejected
// PIANO BOOST (original feature): Casio keyboard PHONES/OUTPUT -> LINE IN.
//   In the answer state the VGA shows 4 keys; playing them in order reloads
//   the 10 s countdown, once per game.
module project #(
    parameter CLKS_PER_MS = 50000,     // shrink only for simulation
    parameter UART_BAUD   = 9600
)(
    input  wire        CLOCK_50,
    input  wire [3:0]  KEY,
    input  wire [17:0] SW,
    input  wire        IRDA_RXD,
    input  wire        UART_RXD,       // RS-232 RX (PIN_G12 via ZT3232)
    output wire [6:0]  HEX0, HEX1, HEX2, HEX3, HEX4, HEX5, HEX6, HEX7,
    output wire [8:0]  LEDG,
    output wire [17:0] LEDR,
    output wire [7:0]  LCD_DATA,
    output wire        LCD_RW, LCD_EN, LCD_RS, LCD_ON, LCD_BLON,
    // VGA (ADV7123 DAC) - pins already assigned in project.qsf
    output wire [7:0]  VGA_R, VGA_G, VGA_B,
    output wire        VGA_HS, VGA_VS,
    output wire        VGA_BLANK_N, VGA_SYNC_N, VGA_CLK,
    // audio chip (WM8731): piano keyboard on LINE IN
    input  wire        AUD_ADCDAT,
    output wire        AUD_XCK, AUD_BCLK, AUD_ADCLRCK,
    output wire        AUD_DACLRCK, AUD_DACDAT,
    output wire        I2C_SCLK,
    inout  wire        I2C_SDAT
);
    wire        rst = ~KEY[0];
    wire        tick_1khz;
    wire        start_t5, start_t10, t_5, t_10;
    wire [3:0]  sec_left;
    // IR remote input wires
    wire        ir_num_pulse, ir_play_pulse, ir_back_pulse;
    wire [3:0]  ir_digit;
    // Laptop CV UART hardware communication wires
    wire        uart_baud_en, uart_tick_16x, uart_rx_valid;
    wire [7:0]  uart_rx_data;
    wire        cv_num_pulse, cv_play_pulse, cv_back_pulse, cv_ready;
    wire [3:0]  cv_digit;
    // Unified input wires to game_fsm
    wire        in_num_pulse, in_play_pulse, in_back_pulse;
    wire [3:0]  in_digit;
    wire [3:0]  state;
    wire [1:0]  op_reg;
    wire        op_sel;
    wire [6:0]  op1_reg, op2_reg;
    wire [13:0] ans_reg, result_reg, alu_result, disp_value;
    wire [2:0]  digit_cnt;
    wire        op2_valid, err_flag, f, timer_blank, disp_blank;
    wire [1:0]  outcome;
    wire        mode_reg, mode_ok, char_p1, char_ok, char_p2;   // VGA selections
    // piano boost
    wire signed [15:0] sample;
    wire        sample_tick, note_pulse, boost_pulse, boost_used;
    wire [2:0]  note_id, note, seq_pos;
    wire [11:0] melody;

    tick_gen #(.CLKS_PER_MS(CLKS_PER_MS)) u_tick (
        .clk       (CLOCK_50),
        .tick_1khz (tick_1khz)
    );

    game_timers u_timers (
        .clk       (CLOCK_50),
        .tick_1khz (tick_1khz),
        .start_t5  (start_t5),
        .start_t10 (start_t10),
        .t_5       (t_5),
        .t_10      (t_10),
        .sec_left  (sec_left)
    );

    ir_input u_ir (
        .clk           (CLOCK_50),
        .tick_1khz     (tick_1khz),
        .rst           (rst),
        .IRDA_RXD      (IRDA_RXD),
        .ir_num_pulse  (ir_num_pulse),
        .ir_play_pulse (ir_play_pulse),
        .ir_back_pulse (ir_back_pulse),
        .digit         (ir_digit),
        .key_code      (),
        .press_cnt     ()
    );

    // =====================================================================
    // NEW HARDWARE COMMUNICATION BLOCKS: Laptop Computer-Vision UART Input
    // =====================================================================
    uart_baud_gen #(
        .CLK_FREQ  (50000000),
        .BAUD_RATE (UART_BAUD)
    ) u_baud (
        .clk      (CLOCK_50),
        .rst      (rst),
        .enable   (uart_baud_en),
        .tick_16x (uart_tick_16x)
    );

    uart_rx u_uart_rx (
        .clk      (CLOCK_50),
        .rst      (rst),
        .rx_raw   (UART_RXD),
        .tick_16x (uart_tick_16x),
        .baud_en  (uart_baud_en),
        .rx_data  (uart_rx_data),
        .rx_valid (uart_rx_valid)
    );

    cv_input u_cv (
        .clk           (CLOCK_50),
        .tick_1khz     (tick_1khz),
        .rst           (rst),
        .rx_data       (uart_rx_data),
        .rx_valid      (uart_rx_valid),
        .cv_num_pulse  (cv_num_pulse),
        .cv_play_pulse (cv_play_pulse),
        .cv_back_pulse (cv_back_pulse),
        .cv_digit      (cv_digit),
        .cv_ready      (cv_ready)
    );

    input_mux u_inmux (
        .clk           (CLOCK_50),
        .rst           (rst),
        .cv_en_sw      (SW[1]),
        .ir_num_pulse  (ir_num_pulse),
        .ir_play_pulse (ir_play_pulse),
        .ir_back_pulse (ir_back_pulse),
        .ir_digit      (ir_digit),
        .cv_num_pulse  (cv_num_pulse),
        .cv_play_pulse (cv_play_pulse),
        .cv_back_pulse (cv_back_pulse),
        .cv_digit      (cv_digit),
        .num_pulse     (in_num_pulse),
        .play_pulse    (in_play_pulse),
        .back_pulse    (in_back_pulse),
        .digit         (in_digit)
    );

    game_fsm u_fsm (
        .clk           (CLOCK_50),
        .rst           (rst),
        .SW0           (SW[0]),
        .t_5           (t_5),
        .t_10          (t_10),
        .ir_num_pulse  (in_num_pulse),
        .ir_play_pulse (in_play_pulse),
        .ir_back_pulse (in_back_pulse),
        .digit         (in_digit),
        .alu_result    (alu_result),
        .op2_valid     (op2_valid),
        .boost_pulse   (boost_pulse),
        .start_t5      (start_t5),
        .start_t10     (start_t10),
        .state         (state),
        .op_reg        (op_reg),
        .op_sel        (op_sel),
        .op1_reg       (op1_reg),
        .op2_reg       (op2_reg),
        .ans_reg       (ans_reg),
        .result_reg    (result_reg),
        .digit_cnt     (digit_cnt),
        .err_flag      (err_flag),
        .outcome       (outcome),
        .f             (f),
        .timer_blank   (timer_blank),
        .disp_value    (disp_value),
        .disp_blank    (disp_blank),
        .boost_used    (boost_used),
        .mode_reg      (mode_reg),
        .mode_ok       (mode_ok),
        .char_p1       (char_p1),
        .char_ok       (char_ok),
        .char_p2       (char_p2)
    );

    // =====================================================================
    // Piano boost: sound in -> key recognised -> one pulse per key ->
    // melody check -> boost_pulse to game_fsm
    // =====================================================================
    codec_config u_codec (
        .clk      (CLOCK_50),
        .rst      (rst),
        .I2C_SCLK (I2C_SCLK),
        .I2C_SDAT (I2C_SDAT),
        .cfg_done (),
        .cfg_err  ()
    );

    audio_capture u_audio (
        .clk         (CLOCK_50),
        .AUD_ADCDAT  (AUD_ADCDAT),
        .AUD_XCK     (AUD_XCK),
        .AUD_BCLK    (AUD_BCLK),
        .AUD_ADCLRCK (AUD_ADCLRCK),
        .sample      (sample),
        .sample_tick (sample_tick)
    );
    assign AUD_DACLRCK = AUD_ADCLRCK;    // the DAC is not used
    assign AUD_DACDAT  = 1'b0;

    note_detect u_note (
        .clk         (CLOCK_50),
        .rst         (rst),
        .sample      (sample),
        .sample_tick (sample_tick),
        .note_id     (note_id),
        .level       ()
    );

    piano_input u_piano (
        .clk        (CLOCK_50),
        .tick_1khz  (tick_1khz),
        .rst        (rst),
        .note_id    (note_id),
        .note_pulse (note_pulse),
        .note       (note),
        .press_cnt  ()
    );

    melody_boost u_boost (
        .clk         (CLOCK_50),
        .rst         (rst),
        .state       (state),
        .note_pulse  (note_pulse),
        .note        (note),
        .boost_used  (boost_used),
        .melody      (melody),
        .seq_pos     (seq_pos),
        .boost_pulse (boost_pulse)
    );

    alu u_alu (
        .op        (op_reg),
        .a         (op1_reg),
        .b         (op2_reg),
        .result    (alu_result),
        .op2_valid (op2_valid)
    );

    timer_display u_disp (
        .sec_left (sec_left),
        .blank    (timer_blank),
        .HEX1     (HEX1),
        .HEX0     (HEX0)
    );

    game_display u_gdisp (
        .state      (state),
        .op_reg     (op_reg),
        .op_sel     (op_sel),
        .disp_value (disp_value),
        .disp_blank (disp_blank),
        .HEX2 (HEX2), .HEX3 (HEX3), .HEX4 (HEX4),
        .HEX5 (HEX5), .HEX6 (HEX6), .HEX7 (HEX7)
    );

    lcd_driver u_lcdtext (
        .clk        (CLOCK_50),
        .tick_1khz  (tick_1khz),
        .rst        (rst),
        .state      (state),
        .op_reg     (op_reg),
        .op_sel     (op_sel),
        .op1_reg    (op1_reg),
        .op2_reg    (op2_reg),
        .ans_reg    (ans_reg),
        .result_reg (result_reg),
        .digit_cnt  (digit_cnt),
        .err_flag   (err_flag),
        .outcome    (outcome),
        .LCD_DATA   (LCD_DATA),
        .LCD_RW     (LCD_RW),
        .LCD_EN     (LCD_EN),
        .LCD_RS     (LCD_RS),
        .LCD_ON     (LCD_ON),
        .LCD_BLON   (LCD_BLON)
    );

    led_driver u_leds (
        .f        (f),
        .outcome  (outcome),
        .err_flag (err_flag),
        .LEDG     (LEDG),
        .LEDR     (LEDR)
    );

    // =====================================================================
    // VGA: racing theme.  vga_sync makes the timing, race_anim and
    // celebrate_anim hold the animation registers (updated once per frame),
    // vga_renderer computes the colour of every pixel from the game state.
    // =====================================================================
    localparam S_RESULT = 4'd8;

    wire [9:0]  hcount, vcount;
    wire        pix_en, vga_active, frame_tick;
    wire [7:0]  pix_color;                      // RGB332
    wire [9:0]  scroll, p1_x, p2_x;
    wire [7:0]  frame_cnt, rain_off;
    wire [15:0] lfsr;
    wire        crossed, winner_p2, p1_moving, p2_moving, leg_p1, leg_p2;
    wire [59:0] part_x, part_y;
    wire [5:0]  part_on;

    // the renderer needs 2 pixel clocks per pixel -> RENDER_LAT = 2
    vga_sync #(.RENDER_LAT(2)) u_vga_sync (
        .clk         (CLOCK_50),
        .rst         (rst),
        .color       (pix_color),
        .pix_en      (pix_en),
        .hcount      (hcount),
        .vcount      (vcount),
        .active      (vga_active),
        .frame_tick  (frame_tick),
        .VGA_R       (VGA_R),
        .VGA_G       (VGA_G),
        .VGA_B       (VGA_B),
        .VGA_HS      (VGA_HS),
        .VGA_VS      (VGA_VS),
        .VGA_BLANK_N (VGA_BLANK_N),
        .VGA_SYNC_N  (VGA_SYNC_N),
        .VGA_CLK     (VGA_CLK)
    );

    race_anim u_race (
        .clk        (CLOCK_50),
        .rst        (rst),
        .frame_tick (frame_tick),
        .state      (state),
        .sec_left   (sec_left),
        .outcome    (outcome),
        .mode_reg   (mode_reg),
        .scroll     (scroll),
        .p1_x       (p1_x),
        .p2_x       (p2_x),
        .frame_cnt  (frame_cnt),
        .lfsr       (lfsr),
        .crossed    (crossed),
        .winner_p2  (winner_p2),
        .p1_moving  (p1_moving),
        .p2_moving  (p2_moving),
        .leg_p1     (leg_p1),
        .leg_p2     (leg_p2)
    );

    // winner's sprite box, for the particle spawn point
    wire [9:0] win_x    = winner_p2 ? p2_x : p1_x;
    wire [9:0] win_top  = mode_reg ? (winner_p2 ? 10'd288 : 10'd188)
                                   : (winner_p2 ? 10'd320 : 10'd220);
    wire [9:0] win_w    = mode_reg ? 10'd64 : 10'd128;
    wire [9:0] lane_bot = winner_p2 ? 10'd384 : 10'd284;

    celebrate_anim u_celeb (
        .clk        (CLOCK_50),
        .rst        (rst),
        .frame_tick (frame_tick),
        .active     ((state == S_RESULT) && crossed),
        .win_x      (win_x),
        .win_top    (win_top),
        .win_w      (win_w),
        .lane_bot   (lane_bot),
        .lfsr       (lfsr),
        .frame_cnt  (frame_cnt),
        .part_x     (part_x),
        .part_y     (part_y),
        .part_on    (part_on),
        .rain_off   (rain_off)
    );

    vga_renderer u_render (
        .clk        (CLOCK_50),
        .rst        (rst),
        .pix_en     (pix_en),
        .hcount     (hcount),
        .vcount     (vcount),
        .state      (state),
        .op_reg     (op_reg),
        .op_sel     (op_sel),
        .op1_reg    (op1_reg),
        .op2_reg    (op2_reg),
        .ans_reg    (ans_reg),
        .result_reg (result_reg),
        .digit_cnt  (digit_cnt),
        .err_flag   (err_flag),
        .outcome    (outcome),
        .sec_left   (sec_left),
        .mode_reg   (mode_reg),
        .mode_ok    (mode_ok),
        .char_p1    (char_p1),
        .char_ok    (char_ok),
        .char_p2    (char_p2),
        .melody     (melody),
        .seq_pos    (seq_pos),
        .boost_used (boost_used),
        .scroll     (scroll),
        .p1_x       (p1_x),
        .p2_x       (p2_x),
        .frame_cnt  (frame_cnt),
        .crossed    (crossed),
        .winner_p2  (winner_p2),
        .p1_moving  (p1_moving),
        .p2_moving  (p2_moving),
        .leg_p1     (leg_p1),
        .leg_p2     (leg_p2),
        .part_x     (part_x),
        .part_y     (part_y),
        .part_on    (part_on),
        .rain_off   (rain_off),
        .color      (pix_color)
    );
endmodule
