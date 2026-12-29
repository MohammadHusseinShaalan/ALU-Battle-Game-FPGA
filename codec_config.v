// codec_config.v - BLOCK: sets up the WM8731 audio chip after power-up/reset.
// The chip has 11 registers that are written over the 2-wire (I2C) bus:
//   I2C_SCLK = clock (we drive it), I2C_SDAT = data (open drain: we only pull
//   it low or let it go, the pull-up on the board makes the 1).
// One write = START, 3 bytes (chip address 0x34, then 7-bit register number +
// 9-bit value), STOP.  After every byte the chip pulls SDAT low for one clock
// (ACK).  If an ACK is missing the same register is sent again and cfg_err
// counts up.
//
// Registers written (see WORDS below):
//   R15 reset
//   R0  line in: both channels, 0 dB, not muted
//   R2  line out / headphone volume 0 dB, both channels
//   R4  analog path: line in selected, mic muted, BYPASS on (line in is also
//       sent to LINE OUT, so headphones on the green jack still hear the keys)
//   R5  digital path: ADC high-pass filter on (removes DC), DAC muted
//   R6  power: line in, ADC and output ON; mic, DAC, oscillator OFF
//   R7  format: slave, left justified, 16 bit
//   R8  sampling: normal mode, 256 x fs  (12.5 MHz / 256 = 48.83 kHz)
//   R9  activate
//
// Timing: QUARTER clocks per quarter of an SCLK period (250 -> 50 kHz bus).
module codec_config #(
    parameter QUARTER    = 250,      // CLOCK_50 cycles per quarter bit
    parameter WAIT_QUART = 4000      // power-up wait, in quarter bits (20 ms)
)(
    input  wire       clk,
    input  wire       rst,
    output reg        I2C_SCLK,
    inout  wire       I2C_SDAT,
    output reg        cfg_done,      // 1 = all registers written and acknowledged
    output reg  [3:0] cfg_err        // number of missing ACKs (stops at 15)
);
    localparam N_WORDS = 4'd9;

    reg [15:0] word;                 // {register number [6:0], value [8:0]}
    reg [3:0]  idx;
    always @(*)
        case (idx)
            4'd0:    word = {7'h0F, 9'h000};   // reset
            4'd1:    word = {7'h00, 9'h117};   // line in L+R, 0 dB
            4'd2:    word = {7'h02, 9'h179};   // line out L+R, 0 dB
            4'd3:    word = {7'h04, 9'h00A};   // line in, mic mute, bypass
            4'd4:    word = {7'h05, 9'h008};   // ADC high-pass on, DAC mute
            4'd5:    word = {7'h06, 9'h06A};   // power
            4'd6:    word = {7'h07, 9'h001};   // slave, left justified, 16 bit
            4'd7:    word = {7'h08, 9'h000};   // 256 fs
            default: word = {7'h09, 9'h001};   // active
        endcase

    // 3 bytes, each followed by an ACK slot where we release the line (1)
    wire [26:0] frame = {8'h34, 1'b1, word[15:8], 1'b1, word[7:0], 1'b1};

    // quarter-bit tick
    reg [15:0] qcnt;
    wire       qtick = (qcnt == QUARTER - 1);

    // SDAT: 0 = pull low, 1 = release
    reg sda_out;
    assign I2C_SDAT = sda_out ? 1'bz : 1'b0;

    reg sda_s1, sda_s2;              // synchronise the ACK reading
    always @(posedge clk) begin
        sda_s1 <= I2C_SDAT;
        sda_s2 <= sda_s1;
    end

    localparam ST_WAIT = 3'd0, ST_START = 3'd1, ST_BITS = 3'd2,
               ST_STOP = 3'd3, ST_NEXT  = 3'd4, ST_DONE = 3'd5;

    reg [2:0]  st;
    reg [1:0]  ph;                   // quarter inside the current bit
    reg [4:0]  bitn;                 // 0..26
    reg [26:0] sh;
    reg [12:0] wait_cnt;
    reg        nack;

    wire ack_slot = (bitn == 5'd8) || (bitn == 5'd17) || (bitn == 5'd26);
    wire last_bit = (bitn == 5'd26);

    initial begin
        I2C_SCLK = 1'b1; sda_out = 1'b1; cfg_done = 1'b0; cfg_err = 4'd0;
        st = ST_WAIT; ph = 2'd0; bitn = 5'd0; sh = 27'd0; idx = 4'd0;
        qcnt = 16'd0; wait_cnt = 13'd0; nack = 1'b0;
    end

    always @(posedge clk) begin
        if (rst) begin
            I2C_SCLK <= 1'b1; sda_out <= 1'b1; cfg_done <= 1'b0; cfg_err <= 4'd0;
            st <= ST_WAIT; ph <= 2'd0; bitn <= 5'd0; idx <= 4'd0;
            qcnt <= 16'd0; wait_cnt <= 13'd0; nack <= 1'b0;
        end else begin
            qcnt <= qtick ? 16'd0 : qcnt + 16'd1;
            if (qtick) begin
                ph <= ph + 2'd1;
                case (st)
                    ST_WAIT: begin               // bus idle, both lines high
                        I2C_SCLK <= 1'b1; sda_out <= 1'b1;
                        ph <= 2'd0;
                        if (wait_cnt == WAIT_QUART - 1) begin
                            wait_cnt <= 13'd0;
                            st       <= ST_START;
                        end else
                            wait_cnt <= wait_cnt + 13'd1;
                    end
                    ST_START:                    // SDAT falls while SCLK is high
                        case (ph)
                            2'd0: begin I2C_SCLK <= 1'b1; sda_out <= 1'b1; end
                            2'd1: sda_out <= 1'b0;
                            2'd2: I2C_SCLK <= 1'b0;
                            2'd3: begin
                                sh <= frame; bitn <= 5'd0; nack <= 1'b0;
                                st <= ST_BITS;
                            end
                        endcase
                    ST_BITS:                     // one bit per 4 quarters
                        case (ph)
                            2'd0: sda_out <= sh[26];          // SCLK low: set data
                            2'd1: I2C_SCLK <= 1'b1;
                            2'd2: if (ack_slot && sda_s2) nack <= 1'b1;   // read ACK
                            2'd3: begin
                                I2C_SCLK <= 1'b0;
                                sh       <= {sh[25:0], 1'b1};
                                if (last_bit) st <= ST_STOP;
                                else          bitn <= bitn + 5'd1;
                            end
                        endcase
                    ST_STOP:                     // SDAT rises while SCLK is high
                        case (ph)
                            2'd0: sda_out <= 1'b0;
                            2'd1: I2C_SCLK <= 1'b1;
                            2'd2: sda_out <= 1'b1;
                            2'd3: st <= ST_NEXT;
                        endcase
                    ST_NEXT: begin
                        ph <= 2'd0;
                        if (nack) begin                       // send it again
                            if (cfg_err != 4'd15) cfg_err <= cfg_err + 4'd1;
                            st <= ST_WAIT;
                        end else if (idx == N_WORDS - 4'd1) begin
                            cfg_done <= 1'b1;
                            st       <= ST_DONE;
                        end else begin
                            idx <= idx + 4'd1;
                            st  <= ST_START;
                        end
                    end
                    default: ;                   // ST_DONE: nothing more to do
                endcase
            end
        end
    end
endmodule
