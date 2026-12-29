// RACE_ANIM.v - BLOCK: race animation registers for the VGA.
// (Joey & the Juice restyle: same ports as before, smoother motion inside.)
//
// Everything updates ONCE PER FRAME on frame_tick (start of vsync), except
// the LFSR, which runs every clock so its value at each frame depends on how
// long the players took (better randomness).
//
// Positions are kept in FIXED POINT: 10 integer bits + 4 fraction bits, so a
// racer can move by fractions of a pixel per frame (0.0625 px steps).  The
// outputs p1_x / p2_x are the integer part.
//
//   S_SUSPENSE : scroll += 4 px/frame.  Every time sec_left changes the leader
//                is swapped and each racer gets a new target 200 +/- 6..21 px
//                (LFSR).  Racers EASE toward the target:
//                    x <= x + (target - x) / 8          (every frame)
//                so a 16 px gap closes as 2, 1.75, 1.5 ... px/frame: no snap.
//   S_RESULT   : the winner ACCELERATES (+0.375 px/frame each frame, top
//                speed 8 px/frame); the loser brakes from 3 px/frame to 0
//                (a racer that timed out stays still).  When the winner's
//                nose reaches the end of the finish line, "crossed" goes to 1
//                and every position FREEZES (photo finish).
//   other      : racers wait at x = 200, scroll holds.
//
// Winner rule: P2 wins if the answer was correct (outcome 0) or P1 timed out
// (outcome 2).  P1 wins if the answer was wrong (1) or P2 timed out (3).
module race_anim (
    input  wire       clk,
    input  wire       rst,
    input  wire       frame_tick,      // from vga_sync
    input  wire [3:0] state,           // from game_fsm
    input  wire [3:0] sec_left,        // from game_timers
    input  wire [1:0] outcome,         // from game_fsm
    input  wire       mode_reg,        // 0 = F1, 1 = running
    output reg  [9:0] scroll,          // background scroll offset (px)
    output wire [9:0] p1_x, p2_x,      // left edge of each racer (integer px)
    output reg  [7:0] frame_cnt,       // free-running frame counter
    output reg [15:0] lfsr,            // random source (also used by celebrate_anim)
    output reg        crossed,         // winner has crossed the finish line
    output wire       winner_p2,       // 1 = Player 2 is the winner
    output wire       p1_moving, p2_moving,
    output wire       leg_p1, leg_p2   // sprite frame select (legs / wheels)
);
    localparam S_SUSPENSE = 4'd7, S_RESULT = 4'd8;
    localparam [13:0] X_START = 14'd200 << 4;          // fixed point

    wire [9:0]  w       = mode_reg ? 10'd64 : 10'd128;  // racer width
    wire [9:0]  cross_x = 10'd536 - w;                  // nose at the end of the line

    assign winner_p2 = (outcome == 2'd0) || (outcome == 2'd2);
    wire   timeout   = outcome[1];

    // ---- 16-bit Fibonacci LFSR, taps 16,14,13,11 ----
    always @(posedge clk or posedge rst)
        if (rst) lfsr <= 16'hACE1;
        else     lfsr <= {lfsr[14:0], lfsr[15] ^ lfsr[13] ^ lfsr[12] ^ lfsr[10]};

    reg [13:0] p1f, p2f;           // positions, 10.4 fixed point
    reg [13:0] t1, t2;             // suspense targets (fixed point)
    reg [7:0]  wv, lv;             // winner / loser speed, 4.4 fixed point
    reg [3:0]  prev_state, sec_prev;
    reg        lead;

    assign p1_x = p1f[13:4];
    assign p2_x = p2f[13:4];

    wire [13:0] j1 = {5'd0, 5'd6 + lfsr[2:0] + lfsr[9:7], 4'd0};      // 6..20 px
    wire [13:0] j2 = {5'd0, 5'd6 + lfsr[6:4] + lfsr[12:10], 4'd0};

    // easing step: (target - x) / 8, signed
    function [13:0] ease;
        input [13:0] x, t;
        reg   [14:0] d;
        begin
            d    = {1'b0, t} - {1'b0, x};
            ease = x + {{3{d[14]}}, d[13:3]};
        end
    endfunction

    wire [13:0] wx  = winner_p2 ? p2f : p1f;
    wire [13:0] lx  = winner_p2 ? p1f : p2f;
    wire [13:0] wxn = wx + {6'd0, wv};
    wire [13:0] lxn = lx + {6'd0, lv};

    always @(posedge clk or posedge rst) begin
        if (rst) begin
            scroll <= 10'd0; p1f <= X_START; p2f <= X_START;
            frame_cnt <= 8'd0; crossed <= 1'b0;
            prev_state <= 4'd0; sec_prev <= 4'd0;
            t1 <= X_START; t2 <= X_START; lead <= 1'b0;
            wv <= 8'd0; lv <= 8'd0;
        end else if (frame_tick) begin
            frame_cnt  <= frame_cnt + 8'd1;
            prev_state <= state;
            sec_prev   <= sec_left;

            case (state)
                S_SUSPENSE: begin
                    scroll <= scroll + 10'd4;
                    crossed <= 1'b0;
                    if (prev_state != S_SUSPENSE || sec_left != sec_prev) begin
                        lead <= ~lead;
                        t1 <= lead ? X_START - j1 : X_START + j1;
                        t2 <= lead ? X_START + j2 : X_START - j2;
                    end
                    if (prev_state != S_SUSPENSE) begin
                        p1f <= X_START; p2f <= X_START;
                    end else begin
                        p1f <= ease(p1f, t1);
                        p2f <= ease(p2f, t2);
                    end
                end

                S_RESULT: begin
                    if (prev_state != S_RESULT) begin
                        crossed <= 1'b0;
                        wv <= 8'd8;                              // 0.5 px/frame
                        lv <= timeout ? 8'd0 : 8'd48;            // 3 px/frame
                    end else if (!crossed) begin
                        if (winner_p2) begin p2f <= wxn; p1f <= lxn; end
                        else           begin p1f <= wxn; p2f <= lxn; end
                        wv <= (wv >= 8'd122) ? 8'd128 : wv + 8'd6;   // accelerate to 8 px/frame
                        lv <= (lv >= 8'd2)   ? lv - 8'd2 : 8'd0;     // brake
                        if (wxn[13:4] >= cross_x) crossed <= 1'b1;   // then freeze
                    end
                end

                default: begin
                    p1f <= X_START; p2f <= X_START;
                    crossed <= 1'b0;
                end
            endcase
        end
    end

    // ---- moving flags and sprite frames ----
    wire in_res = (state == S_RESULT);
    wire w_mov  = in_res && !crossed;
    wire l_mov  = in_res && !crossed && (lv != 8'd0);
    assign p1_moving = (state == S_SUSPENSE) || (winner_p2 ? l_mov : w_mov);
    assign p2_moving = (state == S_SUSPENSE) || (winner_p2 ? w_mov : l_mov);

    wire stall_p1 = in_res && (outcome == 2'd2);
    wire stall_p2 = in_res && (outcome == 2'd3);
    assign leg_p1 = stall_p1 ? 1'b0 : (p1_moving ? frame_cnt[3] :  frame_cnt[5]);
    assign leg_p2 = stall_p2 ? 1'b0 : (p2_moving ? ~frame_cnt[3] : ~frame_cnt[5]);
endmodule
