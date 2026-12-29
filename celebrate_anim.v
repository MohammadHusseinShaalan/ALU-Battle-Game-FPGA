// CELEBRATE_ANIM.v - BLOCK: result-sequence timer and the winner's hearts.
// (Joey & the Juice restyle: same ports as before.)
//
// rain_off (port name kept so project.v does not change) is now the RESULT
// SEQUENCE TIMER: frames since the winner crossed the line, 0..255, held at
// 255.  vga_renderer uses it to run the finale:
//     0-1 flash, 2-39 photo finish, 40-55 juice wipe, 52+ card slides in,
//     60+ loser squeezed, confetti, hearts.
//
// 6 particles (hearts and juice drops) burst out of the winner's face on the
// result card.  Each particle has
//   px, py : top-left of its 32x32 box on screen
//   vx     : -3..+3 px/frame  (4-bit signed)
//   vy     : -9..+15 px/frame (5-bit signed), starts at -6..-9
//   alive
// Every frame: vy += 1 (gravity); px += vx + wobble; py += vy.  A particle
// respawns at the face when it falls below y = 470 or leaves the screen.  They
// are launched one per frame (particle i when frame_cnt[2:0] = i).
// win_x / win_top / win_w / lane_bot are no longer needed (the card is at a
// fixed place) but are kept as ports.
module celebrate_anim (
    input  wire        clk,
    input  wire        rst,
    input  wire        frame_tick,
    input  wire        active,         // S_RESULT && crossed
    input  wire [9:0]  win_x,          // (unused)
    input  wire [9:0]  win_top,        // (unused)
    input  wire [9:0]  win_w,          // (unused)
    input  wire [9:0]  lane_bot,       // (unused)
    input  wire [15:0] lfsr,           // from race_anim
    input  wire [7:0]  frame_cnt,      // from race_anim
    output wire [59:0] part_x,         // 6 x 10 bits, particle i in [10i+9:10i]
    output wire [59:0] part_y,
    output wire [5:0]  part_on,
    output reg  [7:0]  rain_off        // = sequence timer (see above)
);
    localparam [7:0] T_HEARTS = 8'd64;          // hearts start with the card
    localparam [9:0] SPAWN_X  = 10'd304;        // face centre on the card - 16
    localparam [9:0] SPAWN_Y  = 10'd126;

    always @(posedge clk or posedge rst)
        if (rst)             rain_off <= 8'd0;
        else if (frame_tick) rain_off <= !active ? 8'd0 :
                                         (rain_off == 8'd255) ? 8'd255 : rain_off + 8'd1;

    wire go = active && (rain_off >= T_HEARTS);

    genvar g;
    generate
        for (g = 0; g < 6; g = g + 1) begin : P
            reg [9:0] px, py;
            reg [3:0] vx;
            reg [4:0] vy;
            reg       alive;

            wire [31:0] lf2 = {lfsr, lfsr};
            wire [15:0] r   = lf2[3*g +: 16];

            wire [2:0] vxr  = (r[4:2] == 3'd7) ? 3'd3 : r[4:2];
            wire [3:0] vx0  = {1'b0, vxr} - 4'd3;                    // -3..+3
            wire [4:0] vy0  = 5'd0 - (5'd6 + {3'd0, r[1:0]});        // -6..-9
            wire [9:0] jit  = {6'd0, r[8:5]} - 10'd8;                // -8..+7

            wire odd = ((g % 2) == 1);
            wire wob = frame_cnt[2] ^ odd;
            wire [9:0] px_n = px + {{6{vx[3]}}, vx} + (wob ? 10'd1 : 10'h3FF);
            wire [9:0] py_n = py + {{5{vy[4]}}, vy};
            wire       gone = (py > 10'd470 && py < 10'd1000) || (px >= 10'd620);

            always @(posedge clk or posedge rst) begin
                if (rst) begin
                    px <= 10'd0; py <= 10'd0; vx <= 4'd0; vy <= 5'd0; alive <= 1'b0;
                end else if (frame_tick) begin
                    if (!go)
                        alive <= 1'b0;
                    else if ((!alive && frame_cnt[2:0] == g) || (alive && gone)) begin
                        alive <= 1'b1;
                        px <= SPAWN_X + jit;
                        py <= SPAWN_Y;
                        vx <= vx0;
                        vy <= vy0;
                    end else if (alive) begin
                        px <= px_n;
                        py <= py_n;
                        if (vy != 5'd15) vy <= vy + 5'd1;
                    end
                end
            end

            assign part_x[10*g +: 10] = px;
            assign part_y[10*g +: 10] = py;
            assign part_on[g]         = alive;
        end
    endgenerate
endmodule
