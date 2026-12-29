// audio_capture.v - BLOCK: gets the sound of the piano keyboard into the FPGA.
// The keyboard's PHONES/OUTPUT is plugged into LINE IN of the board.  The
// WM8731 audio chip converts it to 16-bit samples and sends them one bit at a
// time.  This block makes the three clocks the chip needs and rebuilds the
// samples of the left channel.
//
// Everything comes from one free-running 10-bit counter on CLOCK_50, so there
// is still only one real clock in the design:
//   AUD_XCK     = CLOCK_50 / 4    = 12.5 MHz   (chip master clock)
//   AUD_BCLK    = CLOCK_50 / 16   = 3.125 MHz  (one period per data bit)
//   AUD_ADCLRCK = CLOCK_50 / 1024 = 48.83 kHz  (one period per sample)
// The chip is set to "slave, left justified, 16 bit" by codec_config: the
// first bit (MSB) of the left sample is on AUD_ADCDAT at the first rising
// edge of AUD_BCLK after AUD_ADCLRCK goes high, and the data changes on the
// falling edges.  We read each bit in the middle of the BCLK high phase.
//
//   sample      : last complete left-channel sample (signed)
//   sample_tick : 1 for one clock when a new sample is ready (48.83 kHz)
module audio_capture (
    input  wire               clk,          // CLOCK_50
    input  wire               AUD_ADCDAT,
    output wire               AUD_XCK,
    output wire               AUD_BCLK,
    output wire               AUD_ADCLRCK,
    output reg  signed [15:0] sample,
    output reg                sample_tick
);
    reg [9:0] div;
    initial begin div = 10'd0; sample = 16'sd0; sample_tick = 1'b0; end

    always @(posedge clk) div <= div + 10'd1;

    assign AUD_XCK     = div[1];
    assign AUD_BCLK    = div[3];
    assign AUD_ADCLRCK = ~div[9];           // high = left channel

    // the data pin is asynchronous to us: two flip-flops
    reg dat_s1, dat_s2;
    always @(posedge clk) begin
        dat_s1 <= AUD_ADCDAT;
        dat_s2 <= dat_s1;
    end

    // div[9]   = 0      : left half of the frame
    // div[8:4] = 0..15  : the 16 data bits (bit 15 first)
    // div[3:0] = 13     : inside the BCLK high phase (8..15)
    wire        left_half = !div[9];
    wire [4:0]  bit_no    = div[8:4];
    wire        read_now  = left_half && (bit_no < 5'd16) && (div[3:0] == 4'd13);
    wire        last_bit  = (bit_no == 5'd15);

    reg [14:0] shift;
    initial shift = 15'd0;

    always @(posedge clk) begin
        sample_tick <= 1'b0;
        if (read_now) begin
            shift <= {shift[13:0], dat_s2};
            if (last_bit) begin
                sample      <= {shift, dat_s2};
                sample_tick <= 1'b1;
            end
        end
    end
endmodule
