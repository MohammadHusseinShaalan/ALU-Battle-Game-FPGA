// TB_VGA_FRAME.v - ModelSim testbench: draws ONE VGA frame into a .bmp file,
// so the screen layouts can be checked without the board.
//
// It connects vga_sync + race_anim + celebrate_anim + vga_renderer exactly as
// project.v does, and drives the game registers directly (no IR, no timers).
// Animations normally advance once per real frame (16.8 ms); to reach the
// middle of an animation quickly the testbench sends extra "fast-forward"
// frame ticks before it records the picture.
//
// Choose the screen with the SCENE parameter:
//    0 attract            4 level select        8 result: P2 correct (running)
//    1 mode select        5 challenge (op 2)    9 result: P2 wrong   (F1)
//    2 racer select P1    6 challenge (answer) 10 result: P1 timeout (F1, mid-sprint)
//    3 racer select P2    7 suspense (F1)      11 suspense (running)
//
// ModelSim (run in the folder that contains the .hex files):
//    vlib work
//    vlog tb_vga_frame.v vga_sync.v vga_renderer.v race_anim.v celebrate_anim.v font_rom.v text_draw.v
//    vsim -c -gSCENE=8 tb_vga_frame -do "run -all; quit"
// Output: frame_<SCENE>.bmp (640x480, 24-bit).  One run takes about a minute.
`timescale 1ns/1ps
module tb_vga_frame;
    parameter SCENE = 0;

    reg clk = 1'b0, rst = 1'b1;
    always #10 clk = ~clk;                         // 50 MHz

    // ---- game registers, set per scene ----
    reg [3:0]  state = 0;      reg [1:0]  op_reg = 0;   reg op_sel = 0;
    reg [6:0]  op1_reg = 0, op2_reg = 0;
    reg [13:0] ans_reg = 0, result_reg = 0;
    reg [2:0]  digit_cnt = 0;  reg err_flag = 0;        reg [1:0] outcome = 0;
    reg [3:0]  sec_left = 10;
    reg mode_reg = 0, mode_ok = 0, char_p1 = 0, char_ok = 0, char_p2 = 0;
    // piano boost line on the answer screen (keys C E G C, first one played)
    reg [11:0] melody = {3'd1, 3'd3, 3'd5, 3'd1};  reg [2:0] seq_pos = 3'd1;  reg boost_used = 0;

    // ---- design under test (same wiring as project.v) ----
    wire [9:0] hcount, vcount;  wire pix_en, active, ft_sync;
    wire [7:0] pix_color, VGA_R, VGA_G, VGA_B;
    wire VGA_HS, VGA_VS, VGA_BLANK_N, VGA_SYNC_N, VGA_CLK;
    wire [9:0] scroll, p1_x, p2_x;  wire [7:0] frame_cnt, rain_off;  wire [15:0] lfsr;
    wire crossed, winner_p2, p1_moving, p2_moving, leg_p1, leg_p2;
    wire [59:0] part_x, part_y;  wire [5:0] part_on;

    reg  ft_ff = 1'b0;                             // fast-forward frame ticks
    wire frame_tick = ft_sync | ft_ff;

    vga_sync #(.RENDER_LAT(2)) u_sync (.clk(clk), .rst(rst), .color(pix_color), .pix_en(pix_en),
        .hcount(hcount), .vcount(vcount), .active(active), .frame_tick(ft_sync),
        .VGA_R(VGA_R), .VGA_G(VGA_G), .VGA_B(VGA_B), .VGA_HS(VGA_HS), .VGA_VS(VGA_VS),
        .VGA_BLANK_N(VGA_BLANK_N), .VGA_SYNC_N(VGA_SYNC_N), .VGA_CLK(VGA_CLK));

    race_anim u_race (.clk(clk), .rst(rst), .frame_tick(frame_tick), .state(state),
        .sec_left(sec_left), .outcome(outcome), .mode_reg(mode_reg), .scroll(scroll),
        .p1_x(p1_x), .p2_x(p2_x), .frame_cnt(frame_cnt), .lfsr(lfsr), .crossed(crossed),
        .winner_p2(winner_p2), .p1_moving(p1_moving), .p2_moving(p2_moving),
        .leg_p1(leg_p1), .leg_p2(leg_p2));

    wire [9:0] win_x    = winner_p2 ? p2_x : p1_x;
    wire [9:0] win_top  = mode_reg ? (winner_p2 ? 10'd288 : 10'd188) : (winner_p2 ? 10'd320 : 10'd220);
    wire [9:0] win_w    = mode_reg ? 10'd64 : 10'd128;
    wire [9:0] lane_bot = winner_p2 ? 10'd384 : 10'd284;

    celebrate_anim u_celeb (.clk(clk), .rst(rst), .frame_tick(frame_tick),
        .active((state == 4'd8) && crossed), .win_x(win_x), .win_top(win_top), .win_w(win_w),
        .lane_bot(lane_bot), .lfsr(lfsr), .frame_cnt(frame_cnt),
        .part_x(part_x), .part_y(part_y), .part_on(part_on), .rain_off(rain_off));

    vga_renderer u_render (.clk(clk), .rst(rst), .pix_en(pix_en), .hcount(hcount), .vcount(vcount),
        .state(state), .op_reg(op_reg), .op_sel(op_sel), .op1_reg(op1_reg), .op2_reg(op2_reg),
        .ans_reg(ans_reg), .result_reg(result_reg), .digit_cnt(digit_cnt), .err_flag(err_flag),
        .outcome(outcome), .sec_left(sec_left), .mode_reg(mode_reg), .mode_ok(mode_ok),
        .char_p1(char_p1), .char_ok(char_ok), .char_p2(char_p2),
        .melody(melody), .seq_pos(seq_pos), .boost_used(boost_used), .scroll(scroll), .p1_x(p1_x),
        .p2_x(p2_x), .frame_cnt(frame_cnt), .crossed(crossed), .winner_p2(winner_p2),
        .p1_moving(p1_moving), .p2_moving(p2_moving), .leg_p1(leg_p1), .leg_p2(leg_p2),
        .part_x(part_x), .part_y(part_y), .part_on(part_on), .rain_off(rain_off),
        .color(pix_color));

    // ---- helpers ----
    task ff;                                        // n fast-forward frames
        input integer n; integer i;
        begin
            for (i = 0; i < n; i = i + 1) begin
                @(negedge clk); ft_ff = 1'b1;
                @(negedge clk); ft_ff = 1'b0;
                repeat (5) @(negedge clk);
            end
        end
    endtask

    task race;                                      // suspense with sec_left counting down
        input integer secs; integer s;
        begin
            state = 4'd7; sec_left = 4'd10;
            for (s = 0; s < secs; s = s + 1) begin ff(60); sec_left = sec_left - 4'd1; end
        end
    endtask

    // ---- picture capture: sample the DAC pins on VGA_CLK ----
    reg [7:0] img [0:640*480*3-1];
    integer px = 0, py = 0, f, i, r, c;
    reg capturing = 1'b0, blank_d = 1'b0, vs_d = 1'b1, done = 1'b0;
    reg [31:0] word; integer nb = 0;
    reg [8*16-1:0] fname;

    task put; input [7:0] b;                        // binary write, 4 bytes at a time
        begin
            word[8*nb +: 8] = b; nb = nb + 1;
            if (nb == 4) begin $fwrite(f, "%u", word); nb = 0; word = 32'd0; end
        end
    endtask
    task put32; input [31:0] v;
        begin put(v[7:0]); put(v[15:8]); put(v[23:16]); put(v[31:24]); end
    endtask

    always @(posedge VGA_CLK) begin
        if (capturing) begin
            if (VGA_BLANK_N) begin
                if (px < 640 && py < 480) begin
                    img[(py*640+px)*3]   = VGA_R;
                    img[(py*640+px)*3+1] = VGA_G;
                    img[(py*640+px)*3+2] = VGA_B;
                end
                px = px + 1;
            end
            if (blank_d && !VGA_BLANK_N) begin py = py + 1; px = 0; end
            if (py == 480) begin capturing = 1'b0; done = 1'b1; end
        end
        blank_d = VGA_BLANK_N;
    end

    initial begin
        // ---------- scene set-up ----------
        op1_reg = 7'd12; op2_reg = 7'd7; op_reg = 2'd2; op_sel = 1'b1;
        ans_reg = 14'd84; result_reg = 14'd84; char_p1 = 1'b0; char_p2 = 1'b1;
        repeat (10) @(negedge clk); rst = 1'b0;
        case (SCENE)
            0:  begin state = 4'd1; sec_left = 4'd7; char_p2 = 1'b0; ff(40); end
            1:  begin state = 4'd9; mode_ok = 1'b1; mode_reg = 1'b1; ff(20); end
            2:  begin state = 4'd10; char_ok = 1'b1; char_p1 = 1'b1; ff(20); end
            3:  begin state = 4'd11; char_p1 = 1'b1; char_p2 = 1'b0; end
            4:  begin state = 4'd2; end
            5:  begin state = 4'd5; digit_cnt = 3'd0; op2_reg = 7'd0; err_flag = 1'b1; sec_left = 4'd3; end
            6:  begin state = 4'd6; digit_cnt = 3'd2; sec_left = 4'd8; mode_reg = 1'b1; end
            7:  begin race(4); end
            8:  begin mode_reg = 1'b1; race(3); outcome = 2'd0; state = 4'd8; ff(150); end
            9:  begin ans_reg = 14'd74; race(3); outcome = 2'd1; state = 4'd8; ff(110); end
            10: begin state = 4'd4; ff(5); outcome = 2'd2; state = 4'd8; result_reg = 0; ff(30); end
            11: begin mode_reg = 1'b1; char_p1 = 1'b1; char_p2 = 1'b0; race(6); end
            default: ;
        endcase

        // ---------- record the next complete frame ----------
        @(negedge VGA_VS); @(posedge VGA_VS);
        px = 0; py = 0; capturing = 1'b1;
        wait (done);

        // ---------- write the BMP (24-bit, bottom row first, B G R) ----------
        $sformat(fname, "frame_%0d.bmp", SCENE);
        f = $fopen(fname, "wb");
        word = 32'd0;
        put("B"); put("M"); put32(54 + 640*480*3); put32(0); put32(54);
        put32(40); put32(640); put32(480); put(1); put(0); put(24); put(0);
        put32(0); put32(640*480*3); put32(2835); put32(2835); put32(0); put32(0);
        for (r = 479; r >= 0; r = r - 1)
            for (c = 0; c < 640; c = c + 1) begin
                put(img[(r*640+c)*3+2]); put(img[(r*640+c)*3+1]); put(img[(r*640+c)*3]);
            end
        put(0); put(0);                              // pad to a multiple of 4 bytes
        $fclose(f);
        $display("scene %0d written: p1_x=%0d p2_x=%0d scroll=%0d crossed=%0d parts=%b",
                 SCENE, p1_x, p2_x, scroll, crossed, part_on);
        $finish;
    end
endmodule
