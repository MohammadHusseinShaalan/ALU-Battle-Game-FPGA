// lcd_driver.v - BLOCK: 16x2 LCD text for every state of the game.
// Uses the course LCD_Controller (unchanged) to write one byte at a time.
// After power-up or reset it initialises the LCD, then keeps rewriting both
// lines for ever (about 14 times per second), so the text always follows the
// current state and the digits being typed appear live.
//
// Write sequence (idx): 0..4 init commands, 5 = go to line 1, 6..21 = 16
// characters, 22 = go to line 2, 23..38 = 16 characters, then back to 5.
module lcd_driver (
    input  wire        clk,
    input  wire        tick_1khz,
    input  wire        rst,
    input  wire [3:0]  state,        // from game_fsm
    input  wire [1:0]  op_reg,
    input  wire        op_sel,
    input  wire [6:0]  op1_reg,
    input  wire [6:0]  op2_reg,
    input  wire [13:0] ans_reg,
    input  wire [13:0] result_reg,
    input  wire [2:0]  digit_cnt,
    input  wire        err_flag,
    input  wire [1:0]  outcome,
    output wire [7:0]  LCD_DATA,
    output wire        LCD_RW,
    output wire        LCD_EN,
    output wire        LCD_RS,
    output wire        LCD_ON,
    output wire        LCD_BLON
);
    assign LCD_ON   = 1'b1;          // LCD power on
    assign LCD_BLON = 1'b0;          // this LCD has no backlight

    // ------------------------------------------------------------------
    // 1. Text for the current state: two 16-character lines
    // ------------------------------------------------------------------
    localparam S_ALU_BATTLE = 4'd0, S_READY    = 4'd1, S_OP_SELECT = 4'd2,
               S_OP_WAIT    = 4'd3, S_OP1      = 4'd4, S_OP2       = 4'd5,
               S_ANSWER     = 4'd6, S_SUSPENSE = 4'd7, S_RESULT    = 4'd8,
               S_MODE_SEL   = 4'd9, S_CHAR_P1  = 4'd10, S_CHAR_P2  = 4'd11;  // VGA states

    // decimal digits of the numbers (as ASCII: 8'h30 + digit)
    wire [7:0] a_t = 8'h30 + (op1_reg / 10);
    wire [7:0] a_o = 8'h30 + (op1_reg % 10);
    wire [7:0] b_t = 8'h30 + (op2_reg / 10);
    wire [7:0] b_o = 8'h30 + (op2_reg % 10);

    wire [13:0] num  = (state == S_RESULT) ? result_reg : ans_reg;
    wire [7:0]  n_3  = 8'h30 + ((num / 1000) % 10);
    wire [7:0]  n_2  = 8'h30 + ((num / 100)  % 10);
    wire [7:0]  n_1  = 8'h30 + ((num / 10)   % 10);
    wire [7:0]  n_0  = 8'h30 + ( num         % 10);
    // leading zeros become spaces
    wire [7:0]  c_3  = (num < 14'd1000) ? " " : n_3;
    wire [7:0]  c_2  = (num < 14'd100)  ? " " : n_2;
    wire [7:0]  c_1  = (num < 14'd10)   ? " " : n_1;

    reg [7:0] op_sym;                // + - x /
    always @(*)
        case (op_reg)
            2'd0:    op_sym = "+";
            2'd1:    op_sym = "-";
            2'd2:    op_sym = "x";
            default: op_sym = "/";
        endcase

    reg [127:0] l1, l2;              // character 0 is the leftmost: bits [127:120]
    always @(*) begin
        l1 = "                ";
        l2 = "                ";
        case (state)
            S_ALU_BATTLE: begin
                l1 = "   ALU Battle   ";
            end
            S_READY: begin
                l1 = " Ready to play? ";
                l2 = "  Turn SW0 ON   ";
            end
            S_OP_SELECT: begin
                l1 = "1:+ 2:- 3:x 4:/ ";
                l2 = "Selected:       ";
                if (op_sel) l2[127-8*10 -: 8] = op_sym;
            end
            S_OP_WAIT: begin
                l1 = "Operation:      ";
                case (op_reg)
                    2'd0:    l2 = "Addition        ";
                    2'd1:    l2 = "Subtraction     ";
                    2'd2:    l2 = "Multiplication  ";
                    default: l2 = "Division        ";
                endcase
            end
            S_OP1: begin
                l1 = "P1: 1st operand ";
                l2 = ">               ";
                if (digit_cnt != 3'd0) begin
                    l2[127-8*2 -: 8] = (op1_reg < 7'd10) ? " " : a_t;
                    l2[127-8*3 -: 8] = a_o;
                end
            end
            S_OP2: begin
                l1 = err_flag ? "Invalid! Again: " : "P1: 2nd operand ";
                l2 = ">               ";
                if (digit_cnt != 3'd0) begin
                    l2[127-8*2 -: 8] = (op2_reg < 7'd10) ? " " : b_t;
                    l2[127-8*3 -: 8] = b_o;
                end
            end
            S_ANSWER, S_SUSPENSE: begin
                l1 = (state == S_ANSWER) ? "P2: your answer " : "Answer locked...";
                l2 = "         =      ";          // "12 x  7 = 1234"
                l2[127-8*0  -: 8] = (op1_reg < 7'd10) ? " " : a_t;
                l2[127-8*1  -: 8] = a_o;
                l2[127-8*3  -: 8] = op_sym;
                l2[127-8*5  -: 8] = (op2_reg < 7'd10) ? " " : b_t;
                l2[127-8*6  -: 8] = b_o;
                if (state == S_ANSWER && digit_cnt == 3'd0)
                    l2[127-8*13 -: 8] = "?";
                else begin
                    l2[127-8*10 -: 8] = c_3;
                    l2[127-8*11 -: 8] = c_2;
                    l2[127-8*12 -: 8] = c_1;
                    l2[127-8*13 -: 8] = n_0;
                end
            end
            S_RESULT: begin
                case (outcome)
                    2'd0: begin l1 = "Congratulations!"; l2 = "Correct!        "; end
                    2'd1: begin l1 = "   GAME OVER    "; l2 = "Answer was      "; end
                    2'd2: begin l1 = "   GAME OVER    "; l2 = "P1 out of time  "; end
                    default: begin l1 = "   GAME OVER    "; l2 = "P2 timeout      "; end
                endcase
                if (outcome != 2'd2) begin        // correct answer, right-aligned
                    l2[127-8*12 -: 8] = c_3;
                    l2[127-8*13 -: 8] = c_2;
                    l2[127-8*14 -: 8] = c_1;
                    l2[127-8*15 -: 8] = n_0;
                end
            end
            // VGA selection states (details are on the monitor)
            S_MODE_SEL: begin
                l1 = "P1: pick track  ";
                l2 = "1:F1 2:Run Play ";
            end
            S_CHAR_P1: begin
                l1 = "P1: pick racer  ";
                l2 = "1:Joey 2:Juice  ";
            end
            S_CHAR_P2: begin
                l1 = "P2 gets the     ";
                l2 = "other. Play=OK  ";
            end
            default: ;
        endcase
    end

    // ------------------------------------------------------------------
    // 2. The byte to send for the current position in the sequence
    // ------------------------------------------------------------------
    reg  [5:0] idx;
    reg  [8:0] lut;                  // bit 8 = RS (0 command, 1 character)
    wire [3:0] col1 = idx - 6'd6;    // column on line 1
    wire [3:0] col2 = idx - 6'd23;   // column on line 2
    always @(*) begin
        if      (idx == 6'd0)  lut = 9'h038;      // 8-bit bus, 2 lines
        else if (idx == 6'd1)  lut = 9'h00C;      // display on, cursor off
        else if (idx == 6'd2)  lut = 9'h001;      // clear
        else if (idx == 6'd3)  lut = 9'h006;      // move right after each character
        else if (idx == 6'd4)  lut = 9'h080;
        else if (idx == 6'd5)  lut = 9'h080;      // go to line 1, column 0
        else if (idx <= 6'd21) lut = {1'b1, l1[127 - 8*col1 -: 8]};
        else if (idx == 6'd22) lut = 9'h0C0;      // go to line 2, column 0
        else                   lut = {1'b1, l2[127 - 8*col2 -: 8]};
    end

    // ------------------------------------------------------------------
    // 3. Write FSM
    // ------------------------------------------------------------------
    localparam W_POWER = 3'd0,   // wait 50 ms after power-up / reset
               W_START = 3'd1,   // present the byte, raise start
               W_ACK   = 3'd2,   // wait until the controller has taken it
               W_DONE  = 3'd3,   // wait until the controller has finished
               W_DELAY = 3'd4,   // give the LCD time to execute
               W_NEXT  = 3'd5;   // next position
    localparam POWER_MS = 6'd50, INIT_MS = 6'd5, CHAR_MS = 6'd2;

    reg [2:0] wst;
    reg [5:0] dly;
    reg [7:0] m_data;
    reg       m_rs, m_start;
    wire      m_done;

    initial begin
        wst = W_POWER; dly = 6'd0; idx = 6'd0;
        m_data = 8'd0; m_rs = 1'b0; m_start = 1'b0;
    end

    always @(posedge clk) begin
        if (rst) begin
            wst <= W_POWER; dly <= 6'd0; idx <= 6'd0; m_start <= 1'b0;
        end else begin
            case (wst)
                W_POWER:
                    if (tick_1khz) begin
                        if (dly == POWER_MS - 6'd1) begin dly <= 6'd0; wst <= W_START; end
                        else dly <= dly + 6'd1;
                    end
                W_START: begin
                    m_data  <= lut[7:0];
                    m_rs    <= lut[8];
                    m_start <= 1'b1;
                    wst     <= W_ACK;
                end
                W_ACK:
                    if (!m_done) wst <= W_DONE;
                W_DONE:
                    if (m_done) begin
                        m_start <= 1'b0;
                        wst     <= W_DELAY;
                    end
                W_DELAY:
                    if (tick_1khz) begin
                        if (dly == ((idx < 6'd5) ? INIT_MS : CHAR_MS) - 6'd1) begin
                            dly <= 6'd0; wst <= W_NEXT;
                        end else dly <= dly + 6'd1;
                    end
                W_NEXT: begin
                    idx <= (idx == 6'd38) ? 6'd5 : idx + 6'd1;
                    wst <= W_START;
                end
                default: wst <= W_POWER;
            endcase
        end
    end

    LCD_Controller u_lcd (
        .iDATA    (m_data),
        .iRS      (m_rs),
        .iStart   (m_start),
        .oDone    (m_done),
        .iCLK     (clk),
        .iRST_N   (~rst),
        .LCD_DATA (LCD_DATA),
        .LCD_RW   (LCD_RW),
        .LCD_EN   (LCD_EN),
        .LCD_RS   (LCD_RS)
    );
endmodule
