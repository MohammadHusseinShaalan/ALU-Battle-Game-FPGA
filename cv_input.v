// cv_input.v - BLOCK: Laptop Computer-Vision UART command decoder & Neutral guard.
// Decodes single-byte ASCII commands received from hand_tracker_fpga.py into
// the exact 1-clock pulse interface expected by game_fsm:
//   '0'..'9' (8'h30..8'h39) : hand digit 0..9 -> cv_num_pulse + cv_digit
//   'N' / 'n' (8'h4E/8'h6E) : Neutral position (10 fingers) -> re-arms cv_ready
//                             with NO digit registered
//   'P' / 'p' (8'h50/8'h70) : Confirm / Play -> cv_play_pulse (also re-arms)
//   'B' / 'b' (8'h42/8'h62) : Backspace / Delete -> cv_back_pulse (also re-arms)
// Any other byte (including \r, \n, noise) is safely ignored.
//
// Neutral-Position Rule (10 fingers):
//   After a digit 0..9 is accepted, cv_ready drops to 0 (WAIT_NEUTRAL) so a
//   held gesture or duplicate transmission can never double-register a digit.
//   Showing 10 fingers sends 'N', returning cv_ready to 1 for the next gesture
//   (allowing repeated digits like 55 cleanly).
module cv_input #(
    parameter CMD_LOCKOUT_MS = 250
)(
    input  wire       clk,
    input  wire       tick_1khz,
    input  wire       rst,
    input  wire [7:0] rx_data,
    input  wire       rx_valid,
    output reg        cv_num_pulse,
    output reg        cv_play_pulse,
    output reg        cv_back_pulse,
    output reg  [3:0] cv_digit,
    output reg        cv_ready
);
    localparam [7:0] ASCII_0 = 8'h30,
                     ASCII_9 = 8'h39,
                     ASCII_N = 8'h4E, ASCII_n = 8'h6E,
                     ASCII_P = 8'h50, ASCII_p = 8'h70,
                     ASCII_B = 8'h42, ASCII_b = 8'h62;

    localparam [7:0] LOCK_MAX = CMD_LOCKOUT_MS;

    reg [7:0] cmd_lock;   // ms lockout for Play / Back to prevent double-submit

    initial begin
        cv_num_pulse  = 1'b0;
        cv_play_pulse = 1'b0;
        cv_back_pulse = 1'b0;
        cv_digit      = 4'd0;
        cv_ready      = 1'b1;
        cmd_lock      = 8'd0;
    end

    always @(posedge clk) begin
        cv_num_pulse  <= 1'b0;
        cv_play_pulse <= 1'b0;
        cv_back_pulse <= 1'b0;

        if (rst) begin
            cv_digit <= 4'd0;
            cv_ready <= 1'b1;
            cmd_lock <= 8'd0;
        end else begin
            // Count down Play/Back lockout timer at 1 kHz
            if (tick_1khz && (cmd_lock != 8'd0))
                cmd_lock <= cmd_lock - 8'd1;

            if (rx_valid) begin
                if ((rx_data >= ASCII_0) && (rx_data <= ASCII_9)) begin
                    // Accept digit only when armed (after reset or Neutral '10')
                    if (cv_ready) begin
                        cv_digit     <= rx_data[3:0];
                        cv_num_pulse <= 1'b1;
                        cv_ready     <= 1'b0;   // wait for Neutral (10) next
                    end
                end else if ((rx_data == ASCII_N) || (rx_data == ASCII_n)) begin
                    // Neutral (10 fingers): ready for next gesture, no digit pulse
                    cv_ready <= 1'b1;
                end else if ((rx_data == ASCII_P) || (rx_data == ASCII_p)) begin
                    if (cmd_lock == 8'd0) begin
                        cv_play_pulse <= 1'b1;
                        cmd_lock      <= LOCK_MAX;
                        cv_ready      <= 1'b1;  // ready for next game phase
                    end
                end else if ((rx_data == ASCII_B) || (rx_data == ASCII_b)) begin
                    if (cmd_lock == 8'd0) begin
                        cv_back_pulse <= 1'b1;
                        cmd_lock      <= LOCK_MAX;
                        cv_ready      <= 1'b1;  // ready for replacement digit
                    end
                end
            end
        end
    end
endmodule
