// melody_boost.v - BLOCK: the original feature - "piano boost".
// While Player 2 is entering the answer (state 6) the VGA shows a melody of
// 4 keys.  If Player 2 plays the 4 keys in order on the piano keyboard, this
// block sends boost_pulse and game_fsm reloads the 10-second countdown.
// The boost works once per game (boost_used comes back from game_fsm).
//
// A different melody every game: a 16-bit LFSR runs all the time at 50 MHz.
// Its value is copied at the moment the game enters state 6, which depends
// on when the players pressed their keys, so it cannot be predicted.
// 3 bits of the copy give each key (1..7 = C D E F G A B); a key equal to the
// one before it is moved up by one, so the same key is never asked twice in
// a row.
//
//   melody  : {key1, key2, key3, key4}, 3 bits each
//   seq_pos : how many keys of the melody have been played correctly (0..4)
// Wrong key: start again (it counts as key 1 if it is the first key of the
// melody).
module melody_boost (
    input  wire        clk,
    input  wire        rst,
    input  wire [3:0]  state,        // from game_fsm
    input  wire        note_pulse,   // from piano_input
    input  wire [2:0]  note,
    input  wire        boost_used,   // from game_fsm
    output reg  [11:0] melody,
    output reg  [2:0]  seq_pos,
    output reg         boost_pulse
);
    localparam S_ANSWER = 4'd6;

    // ---------------- free-running LFSR (x^16 + x^14 + x^13 + x^11 + 1) ----------------
    reg [15:0] lfsr;
    wire       fb = lfsr[15] ^ lfsr[13] ^ lfsr[12] ^ lfsr[10];
    initial lfsr = 16'hACE1;
    always @(posedge clk) lfsr <= {lfsr[14:0], fb};

    // ---------------- 4 keys from the LFSR bits ----------------
    function [2:0] to_key;               // 3 bits (0..7) -> key 1..7
        input [2:0] b;
        to_key = (b == 3'd0) ? 3'd4 : b;
    endfunction
    function [2:0] differ;               // key k, but not equal to prev
        input [2:0] k;
        input [2:0] prev;
        differ = (k != prev) ? k : ((k == 3'd7) ? 3'd1 : k + 3'd1);
    endfunction

    wire [2:0] k1 = to_key(lfsr[2:0]);
    wire [2:0] k2 = differ(to_key(lfsr[5:3]),  k1);
    wire [2:0] k3 = differ(to_key(lfsr[8:6]),  k2);
    wire [2:0] k4 = differ(to_key(lfsr[11:9]), k3);

    // ---------------- entering the answer state ----------------
    reg  [3:0] state_d;
    wire       in_answer    = (state == S_ANSWER);
    wire       enter_answer = in_answer && (state_d != S_ANSWER);

    // ---------------- which key is expected now ----------------
    reg [2:0] expected;
    always @(*)
        case (seq_pos)
            3'd0:    expected = melody[11:9];
            3'd1:    expected = melody[8:6];
            3'd2:    expected = melody[5:3];
            default: expected = melody[2:0];
        endcase

    wire listening = in_answer && !boost_used && (seq_pos != 3'd4);
    wire right_key = (note == expected);
    wire first_key = (note == melody[11:9]);
    wire last_step = (seq_pos == 3'd3);

    initial begin
        melody = {3'd1, 3'd3, 3'd5, 3'd1}; seq_pos = 3'd0; boost_pulse = 1'b0;
        state_d = 4'd0;
    end

    always @(posedge clk) begin
        boost_pulse <= 1'b0;
        state_d     <= state;
        if (rst) begin
            seq_pos <= 3'd0;
        end else if (enter_answer) begin         // new melody for this game
            melody  <= {k1, k2, k3, k4};
            seq_pos <= 3'd0;
        end else if (!in_answer) begin
            seq_pos <= 3'd0;
        end else if (listening && note_pulse) begin
            if (right_key) begin
                seq_pos <= seq_pos + 3'd1;
                if (last_step) boost_pulse <= 1'b1;
            end else
                seq_pos <= first_key ? 3'd1 : 3'd0;
        end
    end
endmodule
