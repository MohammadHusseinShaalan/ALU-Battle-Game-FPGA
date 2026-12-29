// note_detect.v - BLOCK: tells which key of the piano keyboard is sounding.
// Every key has its own frequency, so one cycle of its wave lasts a fixed
// number of samples.  The block measures how many samples 8 cycles take and
// looks the result up in a table of the 7 white keys.
//
//   1. Cycle detector with two thresholds (hysteresis): the wave has to go
//      above +THRESH after having been below -THRESH.  Small ripples and
//      noise around zero are therefore not counted as cycles.
//   2. t8 = samples in 8 cycles in a row.  One sample of error on 8 cycles is
//      about 0.1 %, while neighbouring keys are 6 % apart.
//   3. Octaves: t8 is doubled or halved until it is in the range of the
//      middle octave (C4..B4), so the same key in octave 3, 4, 5 or 6 gives
//      the same letter.  It also means a cycle counted twice because of a
//      strong overtone still gives the right letter.
//   4. Table: each key accepts t8 within about +-2.5 % of its ideal value.
//      Black keys fall between two windows and are rejected.
//   5. A key is reported only when two measurements in a row agree.
//   6. No cycle for SILENCE samples -> note_id = 0.
//
// Sample rate = 50 MHz / 1024 = 48828.125 Hz.  Ideal t8 = 8 * fs / f:
//   C4 261.63 Hz -> 1493    D4 293.66 -> 1330    E4 329.63 -> 1185
//   F4 349.23 -> 1118       G4 392.00 ->  997    A4 440.00 ->  888
//   B4 493.88 ->  791
//
//   note_id : 0 = nothing, 1..7 = C D E F G A B.  It stays until silence or
//             until another key is recognised.
//   level   : loudest sample of the last 21 ms (for a level meter)
module note_detect #(
    parameter signed [15:0] THRESH  = 16'sd1500,   // about 5 % of full scale
    parameter        [9:0]  SILENCE = 10'd600      // 12 ms
)(
    input  wire               clk,
    input  wire               rst,
    input  wire signed [15:0] sample,
    input  wire               sample_tick,
    output reg  [2:0]         note_id,
    output reg  [14:0]        level
);
    // ---------------- 1. cycle detector ----------------
    wire above = (sample >  THRESH);
    wire below = (sample < -THRESH);
    reg  high;                               // 1 after +THRESH, 0 after -THRESH
    wire cycle = above && !high;             // start of a new cycle

    // ---------------- 2. samples in 8 cycles ----------------
    reg  [9:0]  gap;                         // samples since the last cycle start
    reg  [12:0] t8;                          // samples in the cycles counted so far
    reg  [2:0]  cyc;                         // cycles counted (0..7)
    reg         started;                     // first cycle start has been seen
    wire        silent   = (gap == SILENCE);
    wire [12:0] t8_new   = t8 + {3'd0, gap} + 13'd1;
    wire        block_ok = cycle && started && (cyc == 3'd7);

    // ---------------- 3. bring t8 into the middle octave ----------------
    localparam [12:0] OCT_LO = 13'd766, OCT_HI = 13'd1531;
    reg [12:0] tn;                           // 0 = outside the 4 octaves
    always @(*) begin
        if      (t8_new >= OCT_LO && t8_new < OCT_HI)                  tn = t8_new;          // octave 4
        else if (t8_new >= (OCT_LO >> 1) && t8_new < OCT_LO)           tn = t8_new << 1;     // octave 5
        else if (t8_new >= (OCT_LO >> 2) && t8_new < (OCT_LO >> 1))    tn = t8_new << 2;     // octave 6
        else if (t8_new >= OCT_HI && t8_new < (OCT_HI << 1))           tn = t8_new >> 1;     // octave 3
        else                                                           tn = 13'd0;
    end

    // ---------------- 4. table of the 7 white keys ----------------
    function in_win;
        input [12:0] t;
        input [12:0] centre;
        reg   [12:0] tol;
        begin
            tol    = centre / 13'd40;        // 2.5 %
            in_win = (t >= centre - tol) && (t <= centre + tol);
        end
    endfunction

    reg [2:0] cand;
    always @(*) begin
        if      (in_win(tn, 13'd1493)) cand = 3'd1;   // C
        else if (in_win(tn, 13'd1330)) cand = 3'd2;   // D
        else if (in_win(tn, 13'd1185)) cand = 3'd3;   // E
        else if (in_win(tn, 13'd1118)) cand = 3'd4;   // F
        else if (in_win(tn, 13'd997))  cand = 3'd5;   // G
        else if (in_win(tn, 13'd888))  cand = 3'd6;   // A
        else if (in_win(tn, 13'd791))  cand = 3'd7;   // B
        else                           cand = 3'd0;
    end

    // ---------------- 5, 6. two equal measurements / silence ----------------
    reg [2:0] last_cand;

    // level meter
    wire [14:0] mag = sample[15] ? ~sample[14:0] : sample[14:0];
    reg  [14:0] peak;
    reg  [9:0]  win;

    initial begin
        high = 1'b0; gap = 10'd0; t8 = 13'd0; cyc = 3'd0; started = 1'b0;
        last_cand = 3'd0; note_id = 3'd0; level = 15'd0; peak = 15'd0; win = 10'd0;
    end

    always @(posedge clk) begin
        if (rst) begin
            high <= 1'b0; gap <= 10'd0; t8 <= 13'd0; cyc <= 3'd0; started <= 1'b0;
            last_cand <= 3'd0; note_id <= 3'd0; level <= 15'd0; peak <= 15'd0; win <= 10'd0;
        end else if (sample_tick) begin
            if (above)      high <= 1'b1;
            else if (below) high <= 1'b0;

            if (cycle) begin
                gap <= 10'd0;
                if (!started) begin                  // first cycle: start measuring
                    started <= 1'b1;
                    t8      <= 13'd0;
                    cyc     <= 3'd0;
                end else if (cyc == 3'd7) begin      // 8 cycles done
                    t8        <= 13'd0;
                    cyc       <= 3'd0;
                    last_cand <= cand;
                    if (cand != 3'd0 && cand == last_cand)
                        note_id <= cand;
                end else begin
                    t8  <= t8_new;
                    cyc <= cyc + 3'd1;
                end
            end else if (silent) begin               // the key was released
                started   <= 1'b0;
                t8        <= 13'd0;
                cyc       <= 3'd0;
                last_cand <= 3'd0;
                note_id   <= 3'd0;
            end else
                gap <= gap + 10'd1;

            // loudest sample of every 1024-sample window
            win <= win + 10'd1;
            if (win == 10'd1023) begin
                level <= (mag > peak) ? mag : peak;
                peak  <= 15'd0;
            end else if (mag > peak)
                peak <= mag;
        end
    end
endmodule
