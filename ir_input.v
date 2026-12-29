// ir_input.v - BLOCK: IR remote input with a one-press filter.
// Wraps the Terasic NEC decoder (IR_RECEIVE, from the DE2-115 System CD) and
// turns each intentional button press into exactly ONE one-clock pulse:
//   ir_num_pulse  + digit : a numeric key 0..9 was pressed
//   ir_play_pulse         : the Play key was pressed (confirm)
//   ir_back_pulse         : the Return key was pressed (delete the last digit)
// Any other key gives no pulse.  A held button gives one pulse only: after a
// press is accepted the block waits in LOCKOUT until the IR line has been
// silent for LOCKOUT_MS, so repeat frames and re-sent frames are ignored.
//
// Debug outputs (used for the Step 1 board test):
//   key_code  : key code of the last accepted press
//   press_cnt : number of accepted presses, 0..9 then wraps
//
// Key codes (DE2-115 manual Table 6-3): 0..9 = 0x00..0x09, Play = 0x16,
// Return = 0x17.
module ir_input #(
    parameter LOCKOUT_MS = 150
)(
    input  wire       clk,
    input  wire       tick_1khz,
    input  wire       rst,            // 1 = clear everything, drop pending input
    input  wire       IRDA_RXD,
    output reg        ir_num_pulse,
    output reg        ir_play_pulse,
    output reg        ir_back_pulse,
    output reg  [3:0] digit,
    output reg  [7:0] key_code,
    output reg  [3:0] press_cnt
);
    localparam KEY_PLAY = 8'h16;
    localparam KEY_BACK = 8'h17;
    localparam IDLE     = 1'b0;
    localparam LOCKOUT  = 1'b1;

    // synchronise the asynchronous IR line to the clock
    reg ir_s1, ir_s2;
    initial begin ir_s1 = 1'b1; ir_s2 = 1'b1; end
    always @(posedge clk) begin
        ir_s1 <= IRDA_RXD;
        ir_s2 <= ir_s1;
    end

    // Terasic decoder: data_ready is a LEVEL that stays high for a few ms,
    // and oDATA is valid one clock after it rises.
    wire        data_ready;
    wire [31:0] data;
    IR_RECEIVE u_ir (
        .iCLK        (clk),
        .iRST_n      (~rst),
        .iIRDA       (ir_s2),
        .oDATA_READY (data_ready),
        .oDATA       (data)
    );

    reg rdy_d1, rdy_d2;
    initial begin rdy_d1 = 1'b0; rdy_d2 = 1'b0; end
    always @(posedge clk) begin
        rdy_d1 <= data_ready;
        rdy_d2 <= rdy_d1;
    end
    wire       new_frame = rdy_d1 & ~rdy_d2;   // one clock per received frame
    wire [7:0] code      = data[23:16];        // key code field

    // one-press filter
    reg       state;
    reg [7:0] lock_cnt;

    initial begin
        state = IDLE; lock_cnt = 8'd0;
        ir_num_pulse = 1'b0; ir_play_pulse = 1'b0; ir_back_pulse = 1'b0;
        digit = 4'd0; key_code = 8'd0; press_cnt = 4'd0;
    end

    always @(posedge clk) begin
        ir_num_pulse  <= 1'b0;                 // pulses last one clock
        ir_play_pulse <= 1'b0;
        ir_back_pulse <= 1'b0;
        if (rst) begin
            state     <= IDLE;
            lock_cnt  <= 8'd0;
            digit     <= 4'd0;
            key_code  <= 8'd0;
            press_cnt <= 4'd0;
        end else begin
            case (state)
                IDLE:
                    if (new_frame) begin
                        key_code  <= code;
                        press_cnt <= (press_cnt == 4'd9) ? 4'd0 : press_cnt + 4'd1;
                        if (code <= 8'd9) begin
                            ir_num_pulse <= 1'b1;
                            digit        <= code[3:0];
                        end else if (code == KEY_PLAY) begin
                            ir_play_pulse <= 1'b1;
                        end else if (code == KEY_BACK) begin
                            ir_back_pulse <= 1'b1;
                        end
                        lock_cnt <= 8'd0;
                        state    <= LOCKOUT;
                    end
                LOCKOUT:
                    if (!ir_s2)                         // IR line active: button still held
                        lock_cnt <= 8'd0;
                    else if (tick_1khz) begin
                        if (lock_cnt == LOCKOUT_MS - 1)
                            state <= IDLE;              // silent long enough: released
                        else
                            lock_cnt <= lock_cnt + 8'd1;
                    end
            endcase
        end
    end
endmodule
