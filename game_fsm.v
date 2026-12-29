// game_fsm.v - BLOCK: the game controller of ALU Battle.
// One FSM holds every state of the game and is the only driver of the two
// timers (start_t5, start_t10).
//
//   state  name            what happens
//   0      S_ALU_BATTLE    startup screen, 5 s, SW0 must be OFF
//   1      S_READY         "Ready to play?", 10 s to turn SW0 ON
//   2      S_OP_SELECT     Player 1 picks operation 1..4, Play confirms
//   3      S_OP_WAIT       selected operation shown for 5 s
//   4      S_OP1           Player 1 enters operand 1 (10 s)
//   5      S_OP2           Player 1 enters operand 2 (10 s), validated
//   6      S_ANSWER        Player 2 enters the answer (10 s)
//   7      S_SUSPENSE      10 s suspense countdown
//   8      S_RESULT        outcome held until reset (f = 1)
//   9      S_MODE_SEL      VGA: P1 picks the track, IR 1 = F1, IR 2 = running,
//                          then Play (entered from S_READY when SW0 goes ON)
//   10     S_CHAR_P1       VGA: P1 picks a racer, IR 1 = Joey, IR 2 = Juice,
//                          then Play
//   11     S_CHAR_P2       VGA: P2 gets the other racer, Play confirms and
//                          the game continues in S_OP_SELECT
// The three VGA states were added with new numbers (9-11) so states 0-8 keep
// their old numbers on HEX3 and the LCD.  They have no timeout.  A choice can
// not be changed after Play; keys other than 1/2/Play are ignored there.
//
// Editing: in states 4, 5 and 6 the Return key deletes the last digit typed,
// so a wrong digit can be corrected before Play confirms.  It never restarts
// the countdown.
//
// Piano boost (original feature): in state 6, boost_pulse from melody_boost
// (Player 2 played the melody shown on the VGA) reloads the 10 s countdown.
// boost_used allows it only once per game.
//
// rst = 1 (KEY0 pressed) returns to S_ALU_BATTLE from any state and clears
// every register.  A timeout always wins over a key pressed in the same clock.
module game_fsm (
    input  wire        clk,
    input  wire        rst,
    input  wire        SW0,            // raw switch, synchronised inside
    input  wire        t_5,            // 5 s timer done
    input  wire        t_10,           // 10 s timer done
    input  wire        ir_num_pulse,   // one clock per numeric key press
    input  wire        ir_play_pulse,  // one clock per Play press
    input  wire        ir_back_pulse,  // one clock per Return press (delete digit)
    input  wire [3:0]  digit,          // value of the numeric key
    input  wire [13:0] alu_result,     // from the alu block
    input  wire        op2_valid,      // from the alu block
    input  wire        boost_pulse,    // from melody_boost: melody played correctly
    output wire        start_t5,
    output wire        start_t10,
    output reg  [3:0]  state,
    output reg  [1:0]  op_reg,         // 0 add, 1 sub, 2 mul, 3 div
    output reg         op_sel,         // 1 once an operation has been picked
    output reg  [6:0]  op1_reg,
    output reg  [6:0]  op2_reg,
    output reg  [13:0] ans_reg,        // Player 2's answer
    output reg  [13:0] result_reg,     // stored correct ALU result
    output reg  [2:0]  digit_cnt,      // digits typed in the current entry
    output reg         err_flag,       // 1 after a rejected operand 2
    output reg  [1:0]  outcome,        // see OUT_* below, valid when f = 1
    output wire        f,              // 1 = game finished (S_RESULT)
    output wire        timer_blank,    // 1 = no countdown is active
    output reg  [13:0] disp_value,     // number to show for the current state
    output reg         disp_blank,     // 1 = nothing to show
    output reg         boost_used,     // 1 once the piano boost has been taken
    // ---- VGA selections (states 9-11) ----
    output reg         mode_reg,       // 0 = F1 race track, 1 = running track
    output reg         mode_ok,        // 1 once a mode key was pressed
    output reg         char_p1,        // 0 = Joey, 1 = Juice
    output reg         char_ok,        // 1 once a character key was pressed
    output reg         char_p2         // the other character (= ~char_p1)
);
    localparam S_ALU_BATTLE = 4'd0, S_READY    = 4'd1, S_OP_SELECT = 4'd2,
               S_OP_WAIT    = 4'd3, S_OP1      = 4'd4, S_OP2       = 4'd5,
               S_ANSWER     = 4'd6, S_SUSPENSE = 4'd7, S_RESULT    = 4'd8,
               S_MODE_SEL   = 4'd9, S_CHAR_P1  = 4'd10, S_CHAR_P2  = 4'd11;

    localparam OUT_VICTORY = 2'd0, OUT_WRONG = 2'd1,
               OUT_TIMEOUT_P1 = 2'd2, OUT_TIMEOUT_P2 = 2'd3;

    // SW0 is asynchronous and not debounced: two flip-flops
    reg sw_s1, sw_s2;
    initial begin sw_s1 = 1'b0; sw_s2 = 1'b0; end
    always @(posedge clk) begin
        sw_s1 <= SW0;
        sw_s2 <= sw_s1;
    end
    wire sw0 = sw_s2;

    // ---------------- transition conditions ----------------
    wire num_op    = ir_num_pulse && (digit >= 4'd1) && (digit <= 4'd4);
    wire num_12    = ir_num_pulse && ((digit == 4'd1) || (digit == 4'd2));
    wire go_ready  = (state == S_ALU_BATTLE) && !sw0 && t_5;
    wire ready_to  = (state == S_READY) && t_10;                  // back to startup
    wire go_opsel  = (state == S_READY) && !t_10 && sw0;
    wire go_opwait = (state == S_OP_SELECT) && ir_play_pulse && op_sel;
    wire go_op1    = (state == S_OP_WAIT) && t_5;
    wire play_ok   = ir_play_pulse && !t_10 && (digit_cnt != 3'd0);
    wire go_op2    = (state == S_OP1)    && play_ok;
    wire go_answer = (state == S_OP2)    && play_ok &&  op2_valid;
    wire reject    = (state == S_OP2)    && play_ok && !op2_valid;
    wire go_susp   = (state == S_ANSWER) && play_ok;
    wire go_boost  = (state == S_ANSWER) && boost_pulse && !t_10 && !boost_used;
    wire back_ok   = ir_back_pulse && (digit_cnt != 3'd0);   // something to delete

    // ---------------- timer controls (Mealy outputs) ----------------
    // They are asserted in the same clock as the transition, so the timer is
    // already reloaded when the new state looks at its done flag.
    assign start_t5  = rst || ((state == S_ALU_BATTLE) && sw0) || ready_to || go_opwait;
    assign start_t10 = !rst && (go_ready || go_op1 || go_op2 || go_answer || go_susp || go_boost);

    assign f           = (state == S_RESULT);
    assign timer_blank = (state == S_OP_SELECT) || (state == S_RESULT) ||
                         (state == S_MODE_SEL)  || (state == S_CHAR_P1) ||
                         (state == S_CHAR_P2);

    initial begin
        state = S_ALU_BATTLE; op_reg = 2'd0; op_sel = 1'b0;
        op1_reg = 7'd0; op2_reg = 7'd0; ans_reg = 14'd0; result_reg = 14'd0;
        digit_cnt = 3'd0; err_flag = 1'b0; outcome = OUT_VICTORY;
        mode_reg = 1'b0; mode_ok = 1'b0; char_p1 = 1'b0; char_ok = 1'b0; char_p2 = 1'b0;
        boost_used = 1'b0;
    end

    always @(posedge clk) begin
        if (rst) begin
            state      <= S_ALU_BATTLE;
            op_reg     <= 2'd0;
            op_sel     <= 1'b0;
            op1_reg    <= 7'd0;
            op2_reg    <= 7'd0;
            ans_reg    <= 14'd0;
            result_reg <= 14'd0;
            digit_cnt  <= 3'd0;
            err_flag   <= 1'b0;
            outcome    <= OUT_VICTORY;
            mode_reg   <= 1'b0;
            mode_ok    <= 1'b0;
            char_p1    <= 1'b0;
            char_ok    <= 1'b0;
            char_p2    <= 1'b0;
            boost_used <= 1'b0;
        end else begin
            // piano boost: the countdown is reloaded by start_t10 (above);
            // here we only remember that it has been used
            if (go_boost) boost_used <= 1'b1;

            case (state)
                S_ALU_BATTLE:
                    if (go_ready) state <= S_READY;

                S_READY:
                    if (ready_to)      state <= S_ALU_BATTLE;
                    else if (go_opsel) begin     // SW0 ON: VGA selections first
                        mode_ok <= 1'b0;
                        state   <= S_MODE_SEL;
                    end

                S_MODE_SEL:
                    if (num_12) begin                    // 1 = F1, 2 = running
                        mode_reg <= (digit == 4'd2);
                        mode_ok  <= 1'b1;
                    end else if (ir_play_pulse && mode_ok) begin
                        char_ok <= 1'b0;
                        state   <= S_CHAR_P1;
                    end

                S_CHAR_P1:
                    if (num_12) begin                    // 1 = Joey, 2 = Juice
                        char_p1 <= (digit == 4'd2);
                        char_ok <= 1'b1;
                    end else if (ir_play_pulse && char_ok) begin
                        char_p2 <= ~char_p1;             // P2 gets the other one
                        state   <= S_CHAR_P2;
                    end

                S_CHAR_P2:
                    if (ir_play_pulse) begin             // P2 confirms
                        op_sel <= 1'b0;
                        state  <= S_OP_SELECT;
                    end

                S_OP_SELECT:
                    if (num_op) begin                    // keys 1..4, others ignored
                        op_reg <= digit[1:0] - 2'd1;
                        op_sel <= 1'b1;
                    end else if (go_opwait)
                        state <= S_OP_WAIT;

                S_OP_WAIT:
                    if (go_op1) begin
                        op1_reg   <= 7'd0;
                        digit_cnt <= 3'd0;
                        state     <= S_OP1;
                    end

                S_OP1:
                    if (t_10) begin
                        outcome <= OUT_TIMEOUT_P1;
                        state   <= S_RESULT;
                    end else if (ir_num_pulse && digit_cnt < 3'd2) begin
                        op1_reg   <= op1_reg * 7'd10 + {3'd0, digit};
                        digit_cnt <= digit_cnt + 3'd1;
                    end else if (back_ok) begin              // delete last digit
                        op1_reg   <= op1_reg / 7'd10;
                        digit_cnt <= digit_cnt - 3'd1;
                    end else if (go_op2) begin
                        op2_reg   <= 7'd0;
                        digit_cnt <= 3'd0;
                        err_flag  <= 1'b0;
                        state     <= S_OP2;
                    end

                S_OP2:
                    if (t_10) begin
                        outcome <= OUT_TIMEOUT_P1;
                        state   <= S_RESULT;
                    end else if (ir_num_pulse && digit_cnt < 3'd2) begin
                        op2_reg   <= op2_reg * 7'd10 + {3'd0, digit};
                        digit_cnt <= digit_cnt + 3'd1;
                        err_flag  <= 1'b0;
                    end else if (back_ok) begin              // delete last digit
                        op2_reg   <= op2_reg / 7'd10;
                        digit_cnt <= digit_cnt - 3'd1;
                    end else if (go_answer) begin
                        result_reg <= alu_result;        // store the correct result
                        ans_reg    <= 14'd0;
                        digit_cnt  <= 3'd0;
                        boost_used <= 1'b0;
                        state      <= S_ANSWER;
                    end else if (reject) begin           // countdown keeps running
                        op2_reg   <= 7'd0;
                        digit_cnt <= 3'd0;
                        err_flag  <= 1'b1;
                    end

                S_ANSWER:
                    if (t_10) begin
                        outcome <= OUT_TIMEOUT_P2;
                        state   <= S_RESULT;
                    end else if (ir_num_pulse && digit_cnt < 3'd4) begin
                        ans_reg   <= ans_reg * 14'd10 + {10'd0, digit};
                        digit_cnt <= digit_cnt + 3'd1;
                    end else if (back_ok) begin              // delete last digit
                        ans_reg   <= ans_reg / 14'd10;
                        digit_cnt <= digit_cnt - 3'd1;
                    end else if (go_susp)
                        state <= S_SUSPENSE;             // answer is frozen from here

                S_SUSPENSE:
                    if (t_10) begin                      // evaluated exactly once
                        outcome <= (ans_reg == result_reg) ? OUT_VICTORY : OUT_WRONG;
                        state   <= S_RESULT;
                    end

                S_RESULT: ;                              // held until rst

                default: state <= S_ALU_BATTLE;
            endcase
        end
    end

    // number shown for the current state (used by the displays)
    always @(*) begin
        disp_value = 14'd0;
        disp_blank = 1'b1;
        case (state)
            S_OP1:      begin disp_value = {7'd0, op1_reg}; disp_blank = (digit_cnt == 3'd0); end
            S_OP2:      begin disp_value = {7'd0, op2_reg}; disp_blank = (digit_cnt == 3'd0); end
            S_ANSWER:   begin disp_value = ans_reg;         disp_blank = (digit_cnt == 3'd0); end
            S_SUSPENSE: begin disp_value = ans_reg;         disp_blank = 1'b0; end
            S_RESULT:   begin disp_value = result_reg;      disp_blank = (outcome == OUT_TIMEOUT_P1); end
            default: ;
        endcase
    end
endmodule
