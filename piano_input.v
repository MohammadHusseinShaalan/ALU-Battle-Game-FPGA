// piano_input.v - BLOCK: one pulse per key played on the piano keyboard.
// Same job as ir_input does for the remote: a key that is held, or a tone
// that drops out for a moment, must count as ONE press.
//
//   note_id (from note_detect) : 0 = nothing, 1..7 = C D E F G A B
//   note_pulse : 1 for one clock when a new key is played
//   note       : which key (1..7), valid with note_pulse and kept afterwards
//   press_cnt  : number of presses (for testing on a seven-segment display)
//
// FSM:  IDLE (held = 0) --note_id != 0 / pulse--> HELD (held = note)
//       HELD --note_id = another key / pulse--> HELD (held = new note)
//       HELD --note_id = 0 for GAP_MS--> IDLE
// So the same key gives a second pulse only after GAP_MS of silence.
module piano_input #(
    parameter GAP_MS = 80
)(
    input  wire       clk,
    input  wire       tick_1khz,
    input  wire       rst,
    input  wire [2:0] note_id,
    output reg        note_pulse,
    output reg  [2:0] note,
    output reg  [3:0] press_cnt
);
    reg [2:0] held;                  // key currently counted as "down"
    reg [7:0] gap_ms;

    wire sounding = (note_id != 3'd0);
    wire new_key  = sounding && (note_id != held);
    wire gap_done = (gap_ms == GAP_MS);

    initial begin
        note_pulse = 1'b0; note = 3'd0; press_cnt = 4'd0; held = 3'd0; gap_ms = 8'd0;
    end

    always @(posedge clk) begin
        note_pulse <= 1'b0;
        if (rst) begin
            note <= 3'd0; press_cnt <= 4'd0; held <= 3'd0; gap_ms <= 8'd0;
        end else if (new_key) begin
            held       <= note_id;
            note       <= note_id;
            note_pulse <= 1'b1;
            press_cnt  <= press_cnt + 4'd1;
            gap_ms     <= 8'd0;
        end else if (sounding)
            gap_ms <= 8'd0;
        else if (gap_done)
            held <= 3'd0;
        else if (tick_1khz)
            gap_ms <= gap_ms + 8'd1;
    end
endmodule
