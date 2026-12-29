// piano_test.v - TEST top level for the piano keyboard only (not part of the
// game).  Use it to set the keyboard volume and check the key detection
// before running the full game:
//   Project > Set as Top-Level Entity on this file, compile, program.
//   Afterwards set project.v as the top level again.
// It uses the same pin names as project.v, so the pin file is unchanged.
//
//   LEDG0        = audio chip configured (all registers acknowledged)
//   LEDG1        = at least one missing ACK on the I2C bus
//   LEDR[17:0]   = sound level meter (more LEDs = louder).  Aim for about
//                  half of the LEDs while a key is held; all LEDs = too loud.
//   HEX0         = key being heard: 1..7 = C D E F G A B, 0 = nothing
//   HEX2         = last key that produced a pulse
//   HEX4         = number of pulses (one per key press), 0..9, then "-"
//   KEY0         = reset
module piano_test (
    input  wire        CLOCK_50,
    input  wire [3:0]  KEY,
    input  wire        AUD_ADCDAT,
    output wire        AUD_XCK, AUD_BCLK, AUD_ADCLRCK,
    output wire        AUD_DACLRCK, AUD_DACDAT,
    output wire        I2C_SCLK,
    inout  wire        I2C_SDAT,
    output wire [6:0]  HEX0, HEX1, HEX2, HEX3, HEX4, HEX5, HEX6, HEX7,
    output wire [8:0]  LEDG,
    output wire [17:0] LEDR
);
    wire        rst = ~KEY[0];
    wire        tick_1khz, sample_tick, note_pulse, cfg_done;
    wire signed [15:0] sample;
    wire [14:0] level;
    wire [2:0]  note_id, note;
    wire [3:0]  press_cnt, cfg_err;

    tick_gen u_tick (.clk(CLOCK_50), .tick_1khz(tick_1khz));

    codec_config u_codec (.clk(CLOCK_50), .rst(rst), .I2C_SCLK(I2C_SCLK),
        .I2C_SDAT(I2C_SDAT), .cfg_done(cfg_done), .cfg_err(cfg_err));

    audio_capture u_audio (.clk(CLOCK_50), .AUD_ADCDAT(AUD_ADCDAT), .AUD_XCK(AUD_XCK),
        .AUD_BCLK(AUD_BCLK), .AUD_ADCLRCK(AUD_ADCLRCK), .sample(sample),
        .sample_tick(sample_tick));
    assign AUD_DACLRCK = AUD_ADCLRCK;
    assign AUD_DACDAT  = 1'b0;

    note_detect u_note (.clk(CLOCK_50), .rst(rst), .sample(sample),
        .sample_tick(sample_tick), .note_id(note_id), .level(level));

    piano_input u_piano (.clk(CLOCK_50), .tick_1khz(tick_1khz), .rst(rst),
        .note_id(note_id), .note_pulse(note_pulse), .note(note), .press_cnt(press_cnt));

    // level meter: LED i lights when level >= (i + 1) * 1820  (18 steps to full scale)
    genvar i;
    generate
        for (i = 0; i < 18; i = i + 1) begin : meter
            assign LEDR[i] = (level >= (i + 1) * 1820);
        end
    endgenerate

    assign LEDG = {7'd0, (cfg_err != 4'd0), cfg_done};

    seg7_dec u_h0 (.digit({1'b0, note_id}), .blank(1'b0), .seg(HEX0));
    seg7_dec u_h2 (.digit({1'b0, note}),    .blank(1'b0), .seg(HEX2));
    seg7_dec u_h4 (.digit(press_cnt),       .blank(1'b0), .seg(HEX4));
    assign HEX1 = 7'h7F; assign HEX3 = 7'h7F; assign HEX5 = 7'h7F;
    assign HEX6 = 7'h7F; assign HEX7 = 7'h7F;
endmodule
