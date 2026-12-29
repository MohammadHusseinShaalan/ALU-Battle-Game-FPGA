// VGA_SYNC.v - 640x480 @ 60 Hz timing generator and DAC output stage.
//
// Only CLOCK_50 is used as a clock. A divide-by-2 enable (pix_en) makes the
// 25 MHz pixel rate: the counters and the output registers advance only on
// CLOCK_50 edges where pix_en = 1 (every second edge, i.e. every 40 ns).
//
// Timing (in pixels / lines)      visible  front  sync  back   total
//   horizontal                      640     16     96    48     800
//   vertical                        480     10      2    33     525
// 25 MHz / (800 x 525) = 59.5 Hz.  HS and VS are active-low.
//
// Colour input is 8-bit RGB332 (RRRGGGBB). It is widened to 8/8/8 bits for
// the ADV7123 DAC by repeating the bits, so 3'b111 -> 8'hFF and 3'b000 -> 0.
//
// Pipeline: hcount/vcount describe the pixel being asked for NOW. A renderer
// that needs RENDER_LAT pixel clocks to produce that pixel's colour (e.g.
// because of synchronous sprite ROM reads) sets RENDER_LAT, and this module
// delays HS/VS/BLANK by the same amount so everything stays lined up.
// The output stage adds one more register to RGB, HS, VS and BLANK together.
//
// VGA_CLK: the DAC latches RGB on the rising edge of VGA_CLK. The RGB
// registers change on the CLOCK_50 edge where pix_en = 1; pix_en then goes
// low and rises again 20 ns later. Driving VGA_CLK from pix_en therefore puts
// the DAC's rising edge in the middle of each 40 ns data window.
module vga_sync #(
    parameter RENDER_LAT = 0            // renderer latency in pixel clocks
)(
    input  wire        clk,             // CLOCK_50
    input  wire        rst,             // active-high (KEY0 pressed)
    input  wire [7:0]  color,           // RGB332 colour for (hcount, vcount),
                                        // valid RENDER_LAT pixels later
    output reg         pix_en,          // 25 MHz enable (1 of every 2 clocks)
    output reg  [9:0]  hcount,          // 0..799 (0..639 visible)
    output reg  [9:0]  vcount,          // 0..524 (0..479 visible)
    output wire        active,          // (hcount,vcount) is a visible pixel
    output wire        frame_tick,      // 1-clock pulse at the start of vsync
    output reg  [7:0]  VGA_R, VGA_G, VGA_B,
    output reg         VGA_HS, VGA_VS,
    output reg         VGA_BLANK_N,
    output wire        VGA_SYNC_N,
    output wire        VGA_CLK
);
    // ---------------- timing constants ----------------
    localparam H_VIS  = 640, H_FP = 16, H_SYNC = 96, H_BP = 48;
    localparam V_VIS  = 480, V_FP = 10, V_SYNC = 2,  V_BP = 33;
    localparam H_TOT  = H_VIS + H_FP + H_SYNC + H_BP;   // 800
    localparam V_TOT  = V_VIS + V_FP + V_SYNC + V_BP;   // 525
    localparam H_SS   = H_VIS + H_FP;                   // 656 sync start
    localparam H_SE   = H_SS + H_SYNC;                  // 752 sync end
    localparam V_SS   = V_VIS + V_FP;                   // 490 sync start
    localparam V_SE   = V_SS + V_SYNC;                  // 492 sync end

    // ---------------- divide-by-2 pixel enable ----------------
    always @(posedge clk or posedge rst)
        if (rst) pix_en <= 1'b0;
        else     pix_en <= ~pix_en;

    // ---------------- horizontal / vertical counters ----------------
    always @(posedge clk or posedge rst) begin
        if (rst) begin
            hcount <= 10'd0;
            vcount <= 10'd0;
        end else if (pix_en) begin
            if (hcount == H_TOT - 1) begin
                hcount <= 10'd0;
                if (vcount == V_TOT - 1) vcount <= 10'd0;
                else                     vcount <= vcount + 10'd1;
            end else begin
                hcount <= hcount + 10'd1;
            end
        end
    end

    // ---------------- raw (un-delayed) control signals ----------------
    assign active = (hcount < H_VIS) && (vcount < V_VIS);
    wire hs_raw   = ~((hcount >= H_SS) && (hcount < H_SE));   // active low
    wire vs_raw   = ~((vcount >= V_SS) && (vcount < V_SE));   // active low

    // One pulse per frame, at the first pixel of the vsync pulse. Animation
    // registers update on this, while the screen is blank.
    assign frame_tick = pix_en && (hcount == 10'd0) && (vcount == V_SS);

    // ---------------- delay line to match the renderer ----------------
    // Bit 0 = blank_n, bit 1 = hs, bit 2 = vs.
    wire [2:0] ctl_raw = {vs_raw, hs_raw, active};
    wire [2:0] ctl_dly;

    generate
        if (RENDER_LAT == 0) begin : g_nodly
            assign ctl_dly = ctl_raw;
        end else begin : g_dly
            reg [2:0] pipe [0:RENDER_LAT-1];
            integer i;
            always @(posedge clk or posedge rst) begin
                if (rst) begin
                    for (i = 0; i < RENDER_LAT; i = i + 1)
                        pipe[i] <= 3'b110;          // idle: syncs high, blank
                end else if (pix_en) begin
                    pipe[0] <= ctl_raw;
                    for (i = 1; i < RENDER_LAT; i = i + 1)
                        pipe[i] <= pipe[i-1];
                end
            end
            assign ctl_dly = pipe[RENDER_LAT-1];
        end
    endgenerate

    // ---------------- output registers (to the DAC / connector) ----------------
    always @(posedge clk or posedge rst) begin
        if (rst) begin
            VGA_R <= 8'd0; VGA_G <= 8'd0; VGA_B <= 8'd0;
            VGA_HS <= 1'b1; VGA_VS <= 1'b1; VGA_BLANK_N <= 1'b0;
        end else if (pix_en) begin
            VGA_HS      <= ctl_dly[1];
            VGA_VS      <= ctl_dly[2];
            VGA_BLANK_N <= ctl_dly[0];
            if (ctl_dly[0]) begin
                // RGB332 -> 8:8:8 by bit replication
                VGA_R <= {color[7:5], color[7:5], color[7:6]};
                VGA_G <= {color[4:2], color[4:2], color[4:3]};
                VGA_B <= {color[1:0], color[1:0], color[1:0], color[1:0]};
            end else begin
                VGA_R <= 8'd0; VGA_G <= 8'd0; VGA_B <= 8'd0;   // black in blanking
            end
        end
    end

    assign VGA_SYNC_N = 1'b0;           // no sync-on-green
    assign VGA_CLK    = pix_en;         // rises mid-way through each pixel
endmodule
