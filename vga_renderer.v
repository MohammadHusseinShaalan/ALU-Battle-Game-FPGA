// VGA_RENDERER.v - BLOCK: draws every VGA screen on the fly (no framebuffer).
// "Joey & the Juice" restyle.  SAME PORTS and SAME LATENCY (RENDER_LAT = 2)
// as the previous version, so project.v and vga_sync.v are unchanged.
//
// Screens (selected by state):
//   0, 1     Title         badge, ALU BATTLE, both racers on the grid, score
//   9        Track select  two cards with live mini-tracks (racers lapping)
//   10, 11   Racer select  fighting-game split screen, faces, stat bars
//   2        VS slam       first ~1.2 s of state 2 (until a key is pressed)
//   2, 3     Pick a blend  blender + 4 fruits (+ - x /); state 3 = blending
//   4, 5, 6  Challenge     HUD panel, equation, juice-cup timer, piano strip
//   7        The race      parallax city / crowd / banner, jostling racers
//   8        Result        sprint -> flash -> photo finish -> juice wipe ->
//                          results card, loser squeezed, confetti, hearts
//
// Layers, top to bottom:
//   text (smooth 2-bit font, blended over what is below)
//   headings (big bubble letters, heading ROM)
//   overlays (juice wipe, confetti, hearts, stars, viewfinder)
//   sprite layers L0..L7 (sprite atlas; L0/L1 on top)
//   procedural background (panels, tracks, sky, rays ...)
// then the photo-finish flash.
//
// Pipeline (registers enabled by pix_en, 25 MHz):
//   stage 0  combinational from (hcount, vcount): background, text slot
//            hit, sprite boxes -> ROM addresses (ROMs register them)
//   stage 1  ROM data -> transparency, recolour, layer priority, overlays
//   stage 2  text blend, flash -> color (registered again in vga_sync)
//
// Art (made by make_art.py):
//   jj_atlas.hex  256x256 RGB332 sprite atlas, E3 = transparent,
//                 1C / 10 = racer paint (light / dark), 03 = cup liquid
//   jj_heads.hex  16 headings, 256x32, 4-bit palette
//   jj_font.hex   8x16 font, 2 bits per pixel (smooth edges)
//
// Sprite layers are scaled in hardware: screen px -> art px is
//   (screen offset * k) >> 5     k = 32: 1x, 16: 2x, 8: 4x, 11: ~3x ...
// so the same art is used small and big, and k can be animated (VS slam,
// squeezed loser).
//
// Round score (first to 3): kept in this block, NOT cleared by KEY0, so it
// carries over from round to round.  After someone reaches 3 the next round
// starts a new match.
module vga_renderer #(
    parameter [7:0] TRANSP = 8'hE3
)(
    input  wire        clk,
    input  wire        rst,
    input  wire        pix_en,
    input  wire [9:0]  hcount, vcount,
    // ---- game registers (game_fsm / game_timers) ----
    input  wire [3:0]  state,
    input  wire [1:0]  op_reg,
    input  wire        op_sel,
    input  wire [6:0]  op1_reg, op2_reg,
    input  wire [13:0] ans_reg, result_reg,
    input  wire [2:0]  digit_cnt,
    input  wire        err_flag,
    input  wire [1:0]  outcome,
    input  wire [3:0]  sec_left,
    input  wire        mode_reg, mode_ok, char_p1, char_ok, char_p2,
    // ---- piano boost (melody_boost / game_fsm) ----
    input  wire [11:0] melody,
    input  wire [2:0]  seq_pos,
    input  wire        boost_used,
    // ---- race_anim ----
    input  wire [9:0]  scroll, p1_x, p2_x,
    input  wire [7:0]  frame_cnt,
    input  wire        crossed, winner_p2,
    input  wire        p1_moving, p2_moving, leg_p1, leg_p2,
    // ---- celebrate_anim ----
    input  wire [59:0] part_x, part_y,
    input  wire [5:0]  part_on,
    input  wire [7:0]  rain_off,         // = result sequence timer (frames since crossed)
    // ---- pixel out ----
    output reg  [7:0]  color
);
    localparam S_ALU_BATTLE = 4'd0, S_READY    = 4'd1, S_OP_SELECT = 4'd2,
               S_OP_WAIT    = 4'd3, S_OP1      = 4'd4, S_OP2       = 4'd5,
               S_ANSWER     = 4'd6, S_SUSPENSE = 4'd7, S_RESULT    = 4'd8,
               S_MODE_SEL   = 4'd9, S_CHAR_P1  = 4'd10, S_CHAR_P2  = 4'd11;

    // ---------------- colours (RGB332) ----------------
    localparam [7:0] C_BLACK = 8'h00, C_WHITE = 8'hFF, C_INK   = 8'h21,
                     C_HOT   = 8'hE6, C_HOTD  = 8'hA1, C_PINK  = 8'hEE,
                     C_LPINK = 8'hF7, C_PALE  = 8'hFB, C_MINT  = 8'h59,
                     C_MINTD = 8'h11, C_RED   = 8'hE0, C_YEL   = 8'hF8,
                     C_GLASS = 8'hDB, C_GREY  = 8'h92, C_DGREY = 8'h49,
                     C_ASPH  = 8'h49, C_ASPHD = 8'h25, C_ASPHL = 8'h6D,
                     C_KERB  = 8'hE6, C_GRASS = 8'h30, C_GRASD = 8'h2C,
                     C_TART  = 8'hC8, C_TARTD = 8'hA4, C_SHADE = 8'h24,
                     C_STAND = 8'h20, C_STANDL= 8'h41, C_SKYL  = 8'hCE,
                     C_WIN   = 8'hFB, C_STREAK= 8'hDB, C_DOTBG = 8'hFB,
                     C_DOT   = 8'hF6, C_COUNT = 8'hF2, C_SPLITP= 8'hE2,
                     C_SPLITM= 8'h0D, C_ORNG  = 8'hF0, C_LIME  = 8'h7C,
                     C_BERRY = 8'hC1, C_RAY2  = 8'hEA, C_LGRASS= 8'h7D;

    wire [9:0] x = hcount;
    wire [9:0] y = vcount;
    wire signed [11:0] X = {2'b00, x};
    wire signed [11:0] Y = {2'b00, y};

    // =====================================================================
    // Tables (easing curves, sine, small shapes) - generated
    // =====================================================================
    function [5:0] sin6;
        input [5:0] i;
        case (i)
            6'd0: sin6 = 6'd0;
            6'd1: sin6 = 6'd3;
            6'd2: sin6 = 6'd6;
            6'd3: sin6 = 6'd9;
            6'd4: sin6 = 6'd12;
            6'd5: sin6 = 6'd15;
            6'd6: sin6 = 6'd17;
            6'd7: sin6 = 6'd20;
            6'd8: sin6 = 6'd22;
            6'd9: sin6 = 6'd24;
            6'd10: sin6 = 6'd26;
            6'd11: sin6 = 6'd27;
            6'd12: sin6 = 6'd29;
            6'd13: sin6 = 6'd30;
            6'd14: sin6 = 6'd30;
            6'd15: sin6 = 6'd31;
            6'd16: sin6 = 6'd31;
            6'd17: sin6 = 6'd31;
            6'd18: sin6 = 6'd30;
            6'd19: sin6 = 6'd30;
            6'd20: sin6 = 6'd29;
            6'd21: sin6 = 6'd27;
            6'd22: sin6 = 6'd26;
            6'd23: sin6 = 6'd24;
            6'd24: sin6 = 6'd22;
            6'd25: sin6 = 6'd20;
            6'd26: sin6 = 6'd17;
            6'd27: sin6 = 6'd15;
            6'd28: sin6 = 6'd12;
            6'd29: sin6 = 6'd9;
            6'd30: sin6 = 6'd6;
            6'd31: sin6 = 6'd3;
            6'd32: sin6 = 6'd0;
            6'd33: sin6 = 6'd61;
            6'd34: sin6 = 6'd58;
            6'd35: sin6 = 6'd55;
            6'd36: sin6 = 6'd52;
            6'd37: sin6 = 6'd49;
            6'd38: sin6 = 6'd47;
            6'd39: sin6 = 6'd44;
            6'd40: sin6 = 6'd42;
            6'd41: sin6 = 6'd40;
            6'd42: sin6 = 6'd38;
            6'd43: sin6 = 6'd37;
            6'd44: sin6 = 6'd35;
            6'd45: sin6 = 6'd34;
            6'd46: sin6 = 6'd34;
            6'd47: sin6 = 6'd33;
            6'd48: sin6 = 6'd33;
            6'd49: sin6 = 6'd33;
            6'd50: sin6 = 6'd34;
            6'd51: sin6 = 6'd34;
            6'd52: sin6 = 6'd35;
            6'd53: sin6 = 6'd37;
            6'd54: sin6 = 6'd38;
            6'd55: sin6 = 6'd40;
            6'd56: sin6 = 6'd42;
            6'd57: sin6 = 6'd44;
            6'd58: sin6 = 6'd47;
            6'd59: sin6 = 6'd49;
            6'd60: sin6 = 6'd52;
            6'd61: sin6 = 6'd55;
            6'd62: sin6 = 6'd58;
            6'd63: sin6 = 6'd61;
            default: sin6 = 6'd61;
        endcase
    endfunction

    function [10:0] tab_photo_y;
        input [3:0] i;
        case (i)
            4'd0: tab_photo_y = 11'd1978;
            4'd1: tab_photo_y = 11'd1986;
            4'd2: tab_photo_y = 11'd2006;
            4'd3: tab_photo_y = 11'd2035;
            4'd4: tab_photo_y = 11'd22;
            4'd5: tab_photo_y = 11'd58;
            4'd6: tab_photo_y = 11'd93;
            4'd7: tab_photo_y = 11'd122;
            4'd8: tab_photo_y = 11'd142;
            4'd9: tab_photo_y = 11'd150;
            4'd10: tab_photo_y = 11'd150;
            4'd11: tab_photo_y = 11'd150;
            4'd12: tab_photo_y = 11'd150;
            4'd13: tab_photo_y = 11'd150;
            4'd14: tab_photo_y = 11'd150;
            4'd15: tab_photo_y = 11'd150;
            default: tab_photo_y = 11'd150;
        endcase
    endfunction

    function [10:0] tab_wipe;
        input [3:0] i;
        case (i)
            4'd0: tab_wipe = 11'd490;
            4'd1: tab_wipe = 11'd482;
            4'd2: tab_wipe = 11'd461;
            4'd3: tab_wipe = 11'd429;
            4'd4: tab_wipe = 11'd387;
            4'd5: tab_wipe = 11'd338;
            4'd6: tab_wipe = 11'd285;
            4'd7: tab_wipe = 11'd230;
            4'd8: tab_wipe = 11'd175;
            4'd9: tab_wipe = 11'd122;
            4'd10: tab_wipe = 11'd73;
            4'd11: tab_wipe = 11'd31;
            4'd12: tab_wipe = 11'd2047;
            4'd13: tab_wipe = 11'd2026;
            4'd14: tab_wipe = 11'd2018;
            4'd15: tab_wipe = 11'd2018;
            default: tab_wipe = 11'd2018;
        endcase
    endfunction

    function [10:0] tab_card;
        input [3:0] i;
        case (i)
            4'd0: tab_card = 11'd1718;
            4'd1: tab_card = 11'd1859;
            4'd2: tab_card = 11'd1969;
            4'd3: tab_card = 11'd2;
            4'd4: tab_card = 11'd59;
            4'd5: tab_card = 11'd96;
            4'd6: tab_card = 11'd115;
            4'd7: tab_card = 11'd121;
            4'd8: tab_card = 11'd118;
            4'd9: tab_card = 11'd109;
            4'd10: tab_card = 11'd97;
            4'd11: tab_card = 11'd88;
            4'd12: tab_card = 11'd84;
            4'd13: tab_card = 11'd84;
            4'd14: tab_card = 11'd84;
            4'd15: tab_card = 11'd84;
            default: tab_card = 11'd84;
        endcase
    endfunction

    function [5:0] tab_squash;
        input [3:0] i;
        case (i)
            4'd0: tab_squash = 6'd16;
            4'd1: tab_squash = 6'd16;
            4'd2: tab_squash = 6'd18;
            4'd3: tab_squash = 6'd19;
            4'd4: tab_squash = 6'd22;
            4'd5: tab_squash = 6'd24;
            4'd6: tab_squash = 6'd26;
            4'd7: tab_squash = 6'd29;
            4'd8: tab_squash = 6'd30;
            4'd9: tab_squash = 6'd32;
            4'd10: tab_squash = 6'd32;
            4'd11: tab_squash = 6'd32;
            4'd12: tab_squash = 6'd32;
            4'd13: tab_squash = 6'd32;
            4'd14: tab_squash = 6'd32;
            4'd15: tab_squash = 6'd32;
            default: tab_squash = 6'd32;
        endcase
    endfunction

    function [5:0] tab_vs_k;
        input [3:0] i;
        case (i)
            4'd0: tab_vs_k = 6'd3;
            4'd1: tab_vs_k = 6'd4;
            4'd2: tab_vs_k = 6'd5;
            4'd3: tab_vs_k = 6'd6;
            4'd4: tab_vs_k = 6'd8;
            4'd5: tab_vs_k = 6'd9;
            4'd6: tab_vs_k = 6'd10;
            4'd7: tab_vs_k = 6'd10;
            4'd8: tab_vs_k = 6'd10;
            4'd9: tab_vs_k = 6'd10;
            4'd10: tab_vs_k = 6'd10;
            4'd11: tab_vs_k = 6'd10;
            4'd12: tab_vs_k = 6'd10;
            4'd13: tab_vs_k = 6'd10;
            4'd14: tab_vs_k = 6'd10;
            4'd15: tab_vs_k = 6'd10;
            default: tab_vs_k = 6'd10;
        endcase
    endfunction

    function [10:0] tab_vs_x;
        input [3:0] i;
        case (i)
            4'd0: tab_vs_x = 11'd2027;
            4'd1: tab_vs_x = 11'd64;
            4'd2: tab_vs_x = 11'd115;
            4'd3: tab_vs_x = 11'd149;
            4'd4: tab_vs_x = 11'd192;
            4'd5: tab_vs_x = 11'd206;
            4'd6: tab_vs_x = 11'd218;
            4'd7: tab_vs_x = 11'd218;
            4'd8: tab_vs_x = 11'd218;
            4'd9: tab_vs_x = 11'd218;
            4'd10: tab_vs_x = 11'd218;
            4'd11: tab_vs_x = 11'd218;
            4'd12: tab_vs_x = 11'd218;
            4'd13: tab_vs_x = 11'd218;
            4'd14: tab_vs_x = 11'd218;
            4'd15: tab_vs_x = 11'd218;
            default: tab_vs_x = 11'd218;
        endcase
    endfunction

    function [10:0] tab_vs_y;
        input [3:0] i;
        case (i)
            4'd0: tab_vs_y = 11'd65;
            4'd1: tab_vs_y = 11'd108;
            4'd2: tab_vs_y = 11'd134;
            4'd3: tab_vs_y = 11'd151;
            4'd4: tab_vs_y = 11'd172;
            4'd5: tab_vs_y = 11'd179;
            4'd6: tab_vs_y = 11'd185;
            4'd7: tab_vs_y = 11'd185;
            4'd8: tab_vs_y = 11'd185;
            4'd9: tab_vs_y = 11'd185;
            4'd10: tab_vs_y = 11'd185;
            4'd11: tab_vs_y = 11'd185;
            4'd12: tab_vs_y = 11'd185;
            4'd13: tab_vs_y = 11'd185;
            4'd14: tab_vs_y = 11'd185;
            4'd15: tab_vs_y = 11'd185;
            default: tab_vs_y = 11'd185;
        endcase
    endfunction

    function [10:0] tab_slide;
        input [3:0] i;
        case (i)
            4'd0: tab_slide = 11'd420;
            4'd1: tab_slide = 11'd252;
            4'd2: tab_slide = 11'd129;
            4'd3: tab_slide = 11'd45;
            4'd4: tab_slide = 11'd2042;
            4'd5: tab_slide = 11'd2017;
            4'd6: tab_slide = 11'd2010;
            4'd7: tab_slide = 11'd2017;
            4'd8: tab_slide = 11'd2030;
            4'd9: tab_slide = 11'd2042;
            4'd10: tab_slide = 11'd0;
            4'd11: tab_slide = 11'd0;
            4'd12: tab_slide = 11'd0;
            4'd13: tab_slide = 11'd0;
            4'd14: tab_slide = 11'd0;
            4'd15: tab_slide = 11'd0;
            default: tab_slide = 11'd0;
        endcase
    endfunction

    function [4:0] tab_lift;
        input [3:0] i;
        case (i)
            4'd0: tab_lift = 5'd0;
            4'd1: tab_lift = 5'd1;
            4'd2: tab_lift = 5'd3;
            4'd3: tab_lift = 5'd6;
            4'd4: tab_lift = 5'd9;
            4'd5: tab_lift = 5'd11;
            4'd6: tab_lift = 5'd12;
            4'd7: tab_lift = 5'd12;
            4'd8: tab_lift = 5'd12;
            4'd9: tab_lift = 5'd12;
            4'd10: tab_lift = 5'd12;
            4'd11: tab_lift = 5'd12;
            4'd12: tab_lift = 5'd12;
            4'd13: tab_lift = 5'd12;
            4'd14: tab_lift = 5'd12;
            4'd15: tab_lift = 5'd12;
            default: tab_lift = 5'd12;
        endcase
    endfunction

    function [15:0] heart_fill;
        input [3:0] i;
        case (i)
            4'd0: heart_fill = 16'd0;
            4'd1: heart_fill = 16'd0;
            4'd2: heart_fill = 16'd0;
            4'd3: heart_fill = 16'd7800;
            4'd4: heart_fill = 16'd16380;
            4'd5: heart_fill = 16'd16380;
            4'd6: heart_fill = 16'd16380;
            4'd7: heart_fill = 16'd16380;
            4'd8: heart_fill = 16'd8184;
            4'd9: heart_fill = 16'd4080;
            4'd10: heart_fill = 16'd2016;
            4'd11: heart_fill = 16'd960;
            4'd12: heart_fill = 16'd384;
            4'd13: heart_fill = 16'd128;
            4'd14: heart_fill = 16'd0;
            4'd15: heart_fill = 16'd0;
            default: heart_fill = 16'd0;
        endcase
    endfunction

    function [15:0] heart_line;
        input [3:0] i;
        case (i)
            4'd0: heart_line = 16'd0;
            4'd1: heart_line = 16'd0;
            4'd2: heart_line = 16'd7800;
            4'd3: heart_line = 16'd8580;
            4'd4: heart_line = 16'd16386;
            4'd5: heart_line = 16'd16386;
            4'd6: heart_line = 16'd16386;
            4'd7: heart_line = 16'd16386;
            4'd8: heart_line = 16'd8196;
            4'd9: heart_line = 16'd4104;
            4'd10: heart_line = 16'd2064;
            4'd11: heart_line = 16'd1056;
            4'd12: heart_line = 16'd576;
            4'd13: heart_line = 16'd320;
            4'd14: heart_line = 16'd384;
            4'd15: heart_line = 16'd0;
            default: heart_line = 16'd0;
        endcase
    endfunction

    function [15:0] drop_fill;
        input [3:0] i;
        case (i)
            4'd0: drop_fill = 16'd0;
            4'd1: drop_fill = 16'd0;
            4'd2: drop_fill = 16'd0;
            4'd3: drop_fill = 16'd0;
            4'd4: drop_fill = 16'd384;
            4'd5: drop_fill = 16'd448;
            4'd6: drop_fill = 16'd960;
            4'd7: drop_fill = 16'd2016;
            4'd8: drop_fill = 16'd2032;
            4'd9: drop_fill = 16'd4080;
            4'd10: drop_fill = 16'd4080;
            4'd11: drop_fill = 16'd4080;
            4'd12: drop_fill = 16'd4080;
            4'd13: drop_fill = 16'd2016;
            4'd14: drop_fill = 16'd0;
            4'd15: drop_fill = 16'd0;
            default: drop_fill = 16'd0;
        endcase
    endfunction

    function [15:0] drop_line;
        input [3:0] i;
        case (i)
            4'd0: drop_line = 16'd0;
            4'd1: drop_line = 16'd0;
            4'd2: drop_line = 16'd384;
            4'd3: drop_line = 16'd384;
            4'd4: drop_line = 16'd576;
            4'd5: drop_line = 16'd544;
            4'd6: drop_line = 16'd1056;
            4'd7: drop_line = 16'd2064;
            4'd8: drop_line = 16'd2056;
            4'd9: drop_line = 16'd4104;
            4'd10: drop_line = 16'd4104;
            4'd11: drop_line = 16'd4104;
            4'd12: drop_line = 16'd4104;
            4'd13: drop_line = 16'd2064;
            4'd14: drop_line = 16'd2016;
            4'd15: drop_line = 16'd0;
            default: drop_line = 16'd0;
        endcase
    endfunction


    // 4x4 Bayer threshold (0..15) for dithered gradients
    function [3:0] bayer;
        input [1:0] bx, by;
        case ({by, bx})
            4'h0: bayer = 4'd0;  4'h1: bayer = 4'd8;  4'h2: bayer = 4'd2;  4'h3: bayer = 4'd10;
            4'h4: bayer = 4'd12; 4'h5: bayer = 4'd4;  4'h6: bayer = 4'd14; 4'h7: bayer = 4'd6;
            4'h8: bayer = 4'd3;  4'h9: bayer = 4'd11; 4'hA: bayer = 4'd1;  4'hB: bayer = 4'd9;
            4'hC: bayer = 4'd15; 4'hD: bayer = 4'd7;  4'hE: bayer = 4'd13; default: bayer = 4'd5;
        endcase
    endfunction

    // darker copy of a colour (about 40 %)
    function [7:0] dimc;
        input [7:0] c;
        begin
            dimc[7:5] = {1'b0, c[7:6]} - {2'b00, c[7]};
            dimc[4:2] = {1'b0, c[4:3]} - {2'b00, c[4]};
            dimc[1:0] = {1'b0, c[1]};
        end
    endfunction
    // halfway between two colours
    function [7:0] mix50;
        input [7:0] a, b;
        reg [3:0] r, g; reg [2:0] bl;
        begin
            r = a[7:5] + b[7:5]; g = a[4:2] + b[4:2]; bl = a[1:0] + b[1:0];
            mix50 = {r[3:1], g[3:1], bl[2:1]};
        end
    endfunction
    // a + (b - a) * w / 4   (w = 1 or 3) - used for the smooth font edges
    function [7:0] mixw;
        input [7:0] a, b; input w3;
        reg [4:0] r, g; reg [3:0] bl;
        begin
            if (w3) begin r = a[7:5] + 3*b[7:5]; g = a[4:2] + 3*b[4:2]; bl = a[1:0] + 3*b[1:0]; end
            else    begin r = 3*a[7:5] + b[7:5]; g = 3*a[4:2] + b[4:2]; bl = 3*a[1:0] + b[1:0]; end
            r = r + 5'd2; g = g + 5'd2; bl = bl + 4'd2;          // round
            mixw = {r[4:2], g[4:2], bl[3:2]};
        end
    endfunction

    // rounded rectangle test (corners of radius r), signed coordinates
    function rr_in;
        input signed [11:0] px, py, x0, y0, x1, y1;
        input [4:0] r;
        reg signed [11:0] ex, ey;
        reg [10:0] d2;
        begin
            ex = (px < x0 + r) ? (x0 + r - px) : (px > x1 - r) ? (px - (x1 - r)) : 12'sd0;
            ey = (py < y0 + r) ? (y0 + r - py) : (py > y1 - r) ? (py - (y1 - r)) : 12'sd0;
            d2 = ex[5:0] * ex[5:0] + ey[5:0] * ey[5:0];
            rr_in = (px >= x0) && (px <= x1) && (py >= y0) && (py <= y1) && (d2 <= r * r);
        end
    endfunction

    // |v| for small signed values
    function [10:0] absv;
        input signed [11:0] v;
        absv = v[11] ? -v : v;
    endfunction

    // 16 alternating rays around a point (sector parity), multiplier-free
    function ray16;
        input signed [11:0] dx, dy;
        reg [10:0] ax, ay, t1, t2;
        reg [1:0] s; reg [3:0] idx;
        begin
            ax = absv(dx); ay = absv(dy);
            t1 = (ax >> 2) + (ax >> 3) + (ax >> 5);                // ax * 0.41
            t2 = (ax << 1) + t1;                                   // ax * 2.41
            s  = (ay < t1) ? 2'd0 : (ay < ax) ? 2'd1 : (ay < t2) ? 2'd2 : 2'd3;
            idx = {dx[11] ^ dy[11], (dx[11] ^ dy[11]) ? ~s : s};
            ray16 = idx[0] ^ dy[11];
        end
    endfunction

    // cheap 12-bit hash of two small numbers
    function [11:0] hash;
        input [7:0] a, b;
        reg [15:0] h;
        begin
            h = {a, b} * 16'd40503;
            h = h ^ (h >> 7) ^ {b, a};
            hash = h[11:0] ^ h[15:4];
        end
    endfunction

    // =====================================================================
    // Screen decode
    // =====================================================================
    wire attract  = (state == S_ALU_BATTLE) || (state == S_READY);
    wire chal     = (state == S_OP1) || (state == S_OP2) || (state == S_ANSWER);
    wire susp     = (state == S_SUSPENSE);
    wire result   = (state == S_RESULT);
    wire race_scr = chal || susp || result;
    wire mode_scr = (state == S_MODE_SEL);
    wire char_scr = (state == S_CHAR_P1) || (state == S_CHAR_P2);
    wire op_scr   = (state == S_OP_SELECT) || (state == S_OP_WAIT);
    wire md       = mode_reg;                  // 0 = F1, 1 = running
    wire c1       = char_p1;                   // character of P1 (0 Joey, 1 Juice)
    wire c2       = char_p2;
    wire win_char = winner_p2 ? c2 : c1;
    wire [7:0] rt = rain_off;                  // result sequence timer

    // racer geometry (same lanes as before)
    wire [9:0] rw   = md ? 10'd64  : 10'd128;
    wire [9:0] rh   = md ? 10'd96  : 10'd64;
    wire [9:0] top1 = md ? 10'd204 : 10'd220;     // runners stand on their lane lines
    wire [9:0] top2 = md ? 10'd300 : 10'd320;

    // =====================================================================
    // Per-frame animation registers (frame = frame_cnt changed)
    // =====================================================================
    reg  [7:0] fc_prev;
    initial fc_prev = 8'd0;
    always @(posedge clk) fc_prev <= frame_cnt;
    wire ft = (frame_cnt != fc_prev);

    reg [3:0] st_prev;  reg [7:0] st_t;            // frames in this state
    reg [6:0] sel_prev; reg [5:0] sel_t;           // frames since a selection changed
    reg [1:0] sc_joey, sc_juice;                   // round score (not reset by KEY0)
    reg [5:0] cup_lvl;                             // eased timer-cup level
    reg [5:0] boost_t;  reg boost_prev;            // frames since the boost fired
    reg [3:0] wrong_t;  reg [2:0] seq_prev;        // frames since a wrong piano key
    reg [9:0] prog1, prog2;                        // progress-straw icons
    reg [7:0] blend_lvl;                           // blender liquid height
    initial begin
        st_prev = 4'd0; st_t = 8'd0; sel_prev = 7'd0; sel_t = 6'd63;
        sc_joey = 2'd0; sc_juice = 2'd0; cup_lvl = 6'd34; boost_t = 6'd63; boost_prev = 1'b0;
        wrong_t = 4'd15; seq_prev = 3'd0; prog1 = 10'd40; prog2 = 10'd40; blend_lvl = 8'd10;
    end

    wire [6:0] sel_now = {mode_reg, mode_ok, char_p1, char_ok, op_reg, op_sel};
    wire [5:0] cup_tgt = {sec_left, 1'b0} + {1'b0, sec_left, 1'b0} - {2'b00, sec_left} + 6'd4; // 3*sec + 4

    // progress targets
    wire signed [11:0] j1 = {2'b00, p1_x} - 12'sd200;
    wire signed [11:0] j2 = {2'b00, p2_x} - 12'sd200;
    wire [9:0] base_s = 10'd40 + {1'b0, 4'd10 - sec_left, 5'd0};        // 40 + (10-s)*32
    wire signed [11:0] pt1 = susp   ? $signed({2'b00, base_s}) + (j1 <<< 1) :
                             result ? 12'sd360 + j1 : 12'sd40;
    wire signed [11:0] pt2 = susp   ? $signed({2'b00, base_s}) + (j2 <<< 1) :
                             result ? 12'sd360 + j2 : 12'sd40;
    wire [9:0] pc1 = (pt1 < 12'sd24) ? 10'd24 : (pt1 > 12'sd576) ? 10'd576 : pt1[9:0];
    wire [9:0] pc2 = (pt2 < 12'sd24) ? 10'd24 : (pt2 > 12'sd576) ? 10'd576 : pt2[9:0];
    wire [10:0] pd1 = {1'b0, pc1} - {1'b0, prog1};
    wire [10:0] pd2 = {1'b0, pc2} - {1'b0, prog2};

    wire [7:0] blend_tgt = (state == S_OP_WAIT) ? 8'd150 : op_sel ? 8'd70 : 8'd14;

    always @(posedge clk) if (ft) begin
        st_prev <= state;
        st_t    <= (state != st_prev) ? 8'd0 : (st_t == 8'd255) ? 8'd255 : st_t + 8'd1;
        sel_prev <= sel_now;
        sel_t    <= (sel_now != sel_prev) ? 6'd0 : (sel_t == 6'd63) ? 6'd63 : sel_t + 6'd1;
        // score: once, on entering the result
        if (state == S_RESULT && st_prev != S_RESULT) begin
            if (sc_joey == 2'd3 || sc_juice == 2'd3) begin       // new match
                sc_joey  <= win_char ? 2'd0 : 2'd1;
                sc_juice <= win_char ? 2'd1 : 2'd0;
            end else if (win_char) sc_juice <= sc_juice + 2'd1;
            else                   sc_joey  <= sc_joey  + 2'd1;
        end
        // timer cup eases toward its level (refills smoothly after a boost)
        if      (cup_lvl < cup_tgt) cup_lvl <= cup_lvl + ((cup_tgt - cup_lvl > 6'd3) ? 6'd2 : 6'd1);
        else if (cup_lvl > cup_tgt) cup_lvl <= cup_lvl - 6'd1;
        boost_prev <= boost_used;
        boost_t    <= (boost_used && !boost_prev) ? 6'd0 : (boost_t == 6'd63) ? 6'd63 : boost_t + 6'd1;
        seq_prev   <= seq_pos;
        wrong_t    <= (state == S_ANSWER && seq_pos < seq_prev) ? 4'd0 :
                      (wrong_t == 4'd15) ? 4'd15 : wrong_t + 4'd1;
        prog1 <= prog1 + {{3{pd1[10]}}, pd1[9:3]} + ((pd1 != 11'd0 && pd1[10:3] == 8'd0) ? 10'd1 : 10'd0);
        prog2 <= prog2 + {{3{pd2[10]}}, pd2[9:3]} + ((pd2 != 11'd0 && pd2[10:3] == 8'd0) ? 10'd1 : 10'd0);
        if      (blend_lvl + 8'd2 <= blend_tgt) blend_lvl <= blend_lvl + 8'd2;
        else if (blend_lvl > blend_tgt + 8'd2)  blend_lvl <= blend_lvl - 8'd2;
    end

    wire champ = (sc_joey == 2'd3) || (sc_juice == 2'd3);
    wire vs_on = (state == S_OP_SELECT) && !op_sel && (st_t < 8'd76);
    wire [7:0] vs_t = st_t;

    // little bobs
    wire signed [5:0] bob6  = sin6(frame_cnt[6:1]);        // slow, +-31
    wire signed [11:0] bob  = {{9{bob6[5]}}, bob6[5:3]};   // +-4 px

    // result phases
    wire res_x     = result && crossed;
    wire ph_flash  = res_x && (rt < 8'd2);
    wire ph_photo  = res_x && (rt >= 8'd2)  && (rt < 8'd40);
    wire ph_wipe   = res_x && (rt >= 8'd40) && (rt < 8'd56);
    wire ph_card   = res_x && (rt >= 8'd52);
    wire ph_race   = race_scr && !(res_x && rt >= 8'd52);
    wire [3:0]  card_ix = (rt < 8'd52) ? 4'd0 : (rt - 8'd52 > 8'd15) ? 4'd15 : rt[3:0] - 4'd4;
    wire [3:0]  wipe_i = (rt < 8'd40) ? 4'd0 : (rt - 8'd40 > 8'd15) ? 4'd15 : rt[3:0] - 4'd8;
    wire [10:0] card_r = tab_card(card_ix);
    wire [10:0] wipe_r = tab_wipe(wipe_i);
    wire signed [11:0] card_y = $signed({card_r[10], card_r});
    wire signed [11:0] wipe_l = $signed({wipe_r[10], wipe_r});
    wire [7:0] rt60 = (rt < 8'd60) ? 8'd0 : rt - 8'd60;
    wire [5:0] sq_k = tab_squash((rt60 > 8'd15) ? 4'd15 : rt60[3:0]);
    // camera shake right after the flash
    wire signed [11:0] shx = (res_x && rt >= 8'd2 && rt < 8'd7) ? ((rt[0]) ? 12'sd4 : -12'sd3) : 12'sd0;
    wire signed [11:0] shy = (res_x && rt >= 8'd2 && rt < 8'd7) ? ((rt[1]) ? -12'sd3 : 12'sd2) : 12'sd0;

    // =====================================================================
    // Numbers -> text
    // =====================================================================
    wire [7:0]  op1_bcd, op2_bcd;
    wire [15:0] ans_bcd, res_bcd;
    bin2bcd_seq #(.W(7),  .D(2)) u_b1 (.clk(clk), .rst(rst), .bin(op1_reg),    .bcd(op1_bcd));
    bin2bcd_seq #(.W(7),  .D(2)) u_b2 (.clk(clk), .rst(rst), .bin(op2_reg),    .bcd(op2_bcd));
    bin2bcd_seq #(.W(14), .D(4)) u_b3 (.clk(clk), .rst(rst), .bin(ans_reg),    .bcd(ans_bcd));
    bin2bcd_seq #(.W(14), .D(4)) u_b4 (.clk(clk), .rst(rst), .bin(result_reg), .bcd(res_bcd));

    wire [15:0] op1_s = { (op1_bcd[7:4] == 4'd0) ? 8'h20 : {4'h3, op1_bcd[7:4]}, 4'h3, op1_bcd[3:0] };
    wire [15:0] op2_s = { (op2_bcd[7:4] == 4'd0) ? 8'h20 : {4'h3, op2_bcd[7:4]}, 4'h3, op2_bcd[3:0] };
    wire [31:0] ans_s, res_s;
    num_ascii4 u_a1 (.bcd(ans_bcd), .str(ans_s));
    num_ascii4 u_a2 (.bcd(res_bcd), .str(res_s));

    wire        sec10 = (sec_left >= 4'd10);
    wire [3:0]  sec_o = sec10 ? sec_left - 4'd10 : sec_left;
    wire [15:0] sec_s = { sec10 ? "1" : "0", 4'h3, sec_o };

    reg [7:0] sym;
    always @(*)
        case (op_reg)
            2'd0: sym = "+";  2'd1: sym = "-";  2'd2: sym = 8'h7F;  default: sym = 8'h5C;  // x and division sign
        endcase

    wire [39:0] nm1 = c1 ? "Juice" : "Joey ";
    wire [39:0] nm2 = c2 ? "Juice" : "Joey ";
    wire [7:0]  scj1 = "0" + {6'd0, sc_joey};
    wire [7:0]  scu1 = "0" + {6'd0, sc_juice};

    wire [15:0] f_op1 = (state == S_OP1 && digit_cnt == 3'd0) ? " _" : op1_s;
    wire [15:0] f_op2 = (state == S_OP1) ? " ?" :
                        (state == S_OP2 && digit_cnt == 3'd0) ? " _" : op2_s;
    wire [31:0] f_ans = (state == S_OP1 || state == S_OP2) ? "   ?" :
                        (state == S_ANSWER && digit_cnt == 3'd0) ? "   _" : ans_s;
    wire [111:0] eqn  = {f_op1, " ", sym, " ", f_op2, " = ", f_ans};

    function [7:0] key_letter;
        input [2:0] k;
        case (k)
            3'd1: key_letter = "C";  3'd2: key_letter = "D";  3'd3: key_letter = "E";
            3'd4: key_letter = "F";  3'd5: key_letter = "G";  3'd6: key_letter = "A";
            default: key_letter = "B";
        endcase
    endfunction
    wire [7:0] m1 = (seq_pos > 3'd0) ? 8'h60 : key_letter(melody[11:9]);   // 60 = tick
    wire [7:0] m2 = (seq_pos > 3'd1) ? 8'h60 : key_letter(melody[8:6]);
    wire [7:0] m3 = (seq_pos > 3'd2) ? 8'h60 : key_letter(melody[5:3]);
    wire [7:0] m4 = (seq_pos > 3'd3) ? 8'h60 : key_letter(melody[2:0]);
    reg  [2:0] next_key;
    always @(*)
        case (seq_pos)
            3'd0: next_key = melody[11:9]; 3'd1: next_key = melody[8:6];
            3'd2: next_key = melody[5:3];  3'd3: next_key = melody[2:0];
            default: next_key = 3'd0;
        endcase

    // =====================================================================
    // Layout registers: text slots and sprite layers, set per screen.
    // Registered every clock (they change at most once per frame).
    // =====================================================================
    localparam NT = 9;                   // text slots
    localparam TL = 50;                  // characters per slot
    reg              t_en  [0:NT-1];
    reg signed [11:0] t_x  [0:NT-1];
    reg signed [11:0] t_y  [0:NT-1];
    reg  [1:0]       t_sc  [0:NT-1];
    reg  [6:0]       t_n   [0:NT-1];
    reg  [7:0]       t_c   [0:NT-1];
    reg  [8*TL-1:0]  t_s   [0:NT-1];

    localparam NL = 10;                  // sprite layers: 0..7 atlas, 8..9 headings
    reg              l_en  [0:NL-1];
    reg signed [11:0] l_x  [0:NL-1];
    reg signed [11:0] l_y  [0:NL-1];
    reg  [9:0]       l_w   [0:NL-1];     // art width  (px)
    reg  [7:0]       l_h   [0:NL-1];     // art height (px)
    reg  [5:0]       l_kx  [0:NL-1];
    reg  [5:0]       l_ky  [0:NL-1];
    reg  [7:0]       l_ax  [0:NL-1];     // atlas x / heading: unused
    reg  [8:0]       l_ay  [0:NL-1];     // atlas y / heading: id * 32
    reg              l_dim [0:NL-1];
    reg  [1:0]       l_pnt [0:NL-1];     // paint: 0 none, 1 pink, 2 mint, 3 red (cup)
    reg  [5:0]       l_liq [0:NL-1];     // cup: liquid shown on art rows >= l_liq
    reg              l_wrap[0:NL-1];     // banner: endless in x, 512 wide

    // atlas map (see make_art.py)
    localparam [7:0] AX_FACE = 8'd0,   AX_FRUIT = 8'd128, AX_CAR = 8'd0,  AX_CUP = 8'd64,
                     AX_MASC = 8'd96,  AX_JOEY  = 8'd0,   AX_JUICE = 8'd128;
    localparam [8:0] AY_FACE = 9'd0,   AY_CAR   = 9'd32,  AY_NAME = 9'd80, AY_RUN = 9'd112,
                     AY_BADGE = 9'd160, AY_BAN  = 9'd208;
    localparam [3:0] H_TITLE = 4'd0, H_TRACK = 4'd1, H_RACER = 4'd2, H_BLEND = 4'd3,
                     H_JOEYW = 4'd4, H_JUICEW = 4'd5, H_PHOTO = 4'd6, H_TIMEUP = 4'd7,
                     H_GO = 4'd8, H_VS = 4'd9, H_CHAMP = 4'd10, H_READY = 4'd11;

    // frequently used values
    wire [3:0]  run_fr1 = p1_moving ? {2'b00, frame_cnt[3:2]} : {3'b000, frame_cnt[5]};
    wire [3:0]  run_fr2 = p2_moving ? {2'b00, frame_cnt[3:2] + 2'd2} : {3'b000, ~frame_cnt[5]};
    wire [7:0]  lift_sel = {3'd0, tab_lift((sel_t > 6'd15) ? 4'd15 : sel_t[3:0])};
    wire [10:0] slide_r = tab_slide((vs_t > 8'd15) ? 4'd15 : vs_t[3:0]);
    wire signed [11:0] slide = $signed({slide_r[10], slide_r});
    wire [7:0]  vs_i8 = (vs_t < 8'd10) ? 8'd0 : (vs_t - 8'd10 > 8'd15) ? 8'd15 : vs_t - 8'd10;
    wire [3:0]  vs_i = vs_i8[3:0];
    wire [10:0] vs_xr = tab_vs_x(vs_i);
    wire [10:0] vs_yr = tab_vs_y(vs_i);
    wire signed [11:0] vs_x = $signed({vs_xr[10], vs_xr});
    wire signed [11:0] vs_y = $signed({vs_yr[10], vs_yr});
    wire signed [11:0] vs_sh = (vs_t >= 8'd16 && vs_t < 8'd21) ? (vs_t[0] ? 12'sd5 : -12'sd4) : 12'sd0;
    wire [7:0]  ph_i8 = (rt < 8'd2) ? 8'd0 : (rt - 8'd2 > 8'd15) ? 8'd15 : rt - 8'd2;
    wire [10:0] photo_r = tab_photo_y(ph_i8[3:0]);
    wire signed [11:0] photo_y = $signed({photo_r[10], photo_r});
    wire [7:0]  go_i = (st_t > 8'd15) ? 8'd15 : st_t;
    wire [9:0]  sq_h = (sq_k >= 6'd32) ? 10'd32 : (sq_k >= 6'd28) ? 10'd37 : (sq_k >= 6'd24) ? 10'd43 :
                       (sq_k >= 6'd20) ? 10'd51 : (sq_k >= 6'd18) ? 10'd57 : 10'd64;  // 1024 / k

    integer li;
    always @(posedge clk) begin
        for (li = 0; li < NT; li = li + 1) begin
            t_en[li] <= 1'b0; t_x[li] <= 12'sd0; t_y[li] <= 12'sd0; t_sc[li] <= 2'd0;
            t_n[li] <= 7'd1; t_c[li] <= C_WHITE; t_s[li] <= " ";
        end
        for (li = 0; li < NL; li = li + 1) begin
            l_en[li] <= 1'b0; l_x[li] <= 12'sd0; l_y[li] <= 12'sd0; l_w[li] <= 10'd32; l_h[li] <= 8'd32;
            l_kx[li] <= 6'd32; l_ky[li] <= 6'd32; l_ax[li] <= 8'd0; l_ay[li] <= 9'd0;
            l_dim[li] <= 1'b0; l_pnt[li] <= 2'd0; l_liq[li] <= 6'd63; l_wrap[li] <= 1'b0;
        end

        // ----------------------------------------------------------------
        if (attract) begin
            // badge
            l_en[6] <= 1'b1; l_x[6] <= 12'sd192; l_y[6] <= 12'sd10; l_w[6] <= 10'd256; l_h[6] <= 8'd48;
            l_ax[6] <= 8'd0; l_ay[6] <= AY_BADGE;
            // ALU BATTLE heading (2x), bobbing
            l_en[8] <= 1'b1; l_x[8] <= 12'sd64; l_y[8] <= 12'sd70 + bob; l_w[8] <= 10'd256; l_h[8] <= 8'd32;
            l_kx[8] <= 6'd16; l_ky[8] <= 6'd16; l_ay[8] <= {H_TITLE, 5'd0};
            // VS between the cars
            l_en[9] <= 1'b1; l_x[9] <= 12'sd256; l_y[9] <= 12'sd282; l_w[9] <= 10'd64; l_h[9] <= 8'd32;
            l_kx[9] <= 6'd16; l_ky[9] <= 6'd16; l_ay[9] <= {H_VS, 5'd0};
            // cars (Joey left / pink, Juice right / mint)
            l_en[0] <= 1'b1; l_x[0] <= 12'sd80;  l_y[0] <= 12'sd290; l_w[0] <= 10'd64; l_h[0] <= 8'd32;
            l_kx[0] <= 6'd16; l_ky[0] <= 6'd16; l_ax[0] <= AX_CAR; l_ay[0] <= AY_CAR; l_pnt[0] <= 2'd1;
            l_en[1] <= 1'b1; l_x[1] <= 12'sd432; l_y[1] <= 12'sd290; l_w[1] <= 10'd64; l_h[1] <= 8'd32;
            l_kx[1] <= 6'd16; l_ky[1] <= 6'd16; l_ax[1] <= AX_CAR; l_ay[1] <= AY_CAR; l_pnt[1] <= 2'd2;
            // drivers (behind the cars)
            l_en[2] <= 1'b1; l_x[2] <= 12'sd132; l_y[2] <= 12'sd282 - (bob >>> 1); l_ax[2] <= AX_FACE;      l_ay[2] <= AY_FACE;
            l_en[3] <= 1'b1; l_x[3] <= 12'sd484; l_y[3] <= 12'sd282 + (bob >>> 1); l_ax[3] <= AX_FACE + 8'd32; l_ay[3] <= AY_FACE;
            // name bubbles
            l_en[4] <= 1'b1; l_x[4] <= 12'sd80;  l_y[4] <= 12'sd236; l_w[4] <= 10'd128; l_ax[4] <= AX_JOEY;  l_ay[4] <= AY_NAME;
            l_en[5] <= 1'b1; l_x[5] <= 12'sd432; l_y[5] <= 12'sd236; l_w[5] <= 10'd128; l_ax[5] <= AX_JUICE; l_ay[5] <= AY_NAME;
            // text
            if (state == S_READY) begin
                t_en[0] <= frame_cnt[5]; t_x[0] <= 12'sd232; t_y[0] <= 12'sd394; t_sc[0] <= 2'd1; t_n[0] <= 7'd11;
                t_s[0] <= "Turn SW0 on";
            end else begin
                t_en[0] <= 1'b1; t_x[0] <= 12'sd248; t_y[0] <= 12'sd394; t_sc[0] <= 2'd1; t_n[0] <= 7'd9;
                t_s[0] <= "Get ready";
            end
            t_en[1] <= (sc_joey != 2'd0) || (sc_juice != 2'd0);
            t_x[1] <= 12'sd224; t_y[1] <= 12'sd446; t_c[1] <= C_LPINK; t_n[1] <= 7'd24;
            t_s[1] <= {"Score:  Joey ", scj1, " - ", scu1, " Juice"};
            t_en[2] <= 1'b1; t_x[2] <= 12'sd572; t_y[2] <= 12'sd20; t_c[2] <= C_INK; t_n[2] <= 7'd7;
            t_s[2] <= {"Time ", sec_s};
        end

        // ----------------------------------------------------------------
        if (mode_scr) begin
            l_en[8] <= 1'b1; l_x[8] <= 12'sd64; l_y[8] <= 12'sd8; l_w[8] <= 10'd256; l_h[8] <= 8'd32;
            l_kx[8] <= 6'd16; l_ky[8] <= 6'd16; l_ay[8] <= {H_TRACK, 5'd0};
            t_en[0] <= 1'b1; t_x[0] <= 12'sd212; t_y[0] <= 12'sd78; t_c[0] <= C_INK; t_n[0] <= 7'd27;
            t_s[0] <= "P1: press 1 or 2, then Play";
            t_en[1] <= 1'b1; t_x[1] <= 12'sd106; t_y[1] <= 12'sd340 - ((mode_ok && !md) ? $signed({4'd0, lift_sel}) : 12'sd0); t_n[1] <= 7'd16;
            t_s[1] <= "Juice Grand Prix";
            t_en[2] <= 1'b1; t_x[2] <= 12'sd410; t_y[2] <= 12'sd340 - ((mode_ok && md) ? $signed({4'd0, lift_sel}) : 12'sd0); t_n[2] <= 7'd15;
            t_s[2] <= "Smoothie Sprint";
            t_en[3] <= 1'b1; t_x[3] <= 12'sd126; t_y[3] <= 12'sd362 - ((mode_ok && !md) ? $signed({4'd0, lift_sel}) : 12'sd0); t_n[3] <= 7'd11;
            t_c[3] <= C_LPINK; t_s[3] <= "Fast & loud";
            t_en[4] <= 1'b1; t_x[4] <= 12'sd422; t_y[4] <= 12'sd362 - ((mode_ok && md) ? $signed({4'd0, lift_sel}) : 12'sd0); t_n[4] <= 7'd12;
            t_c[4] <= C_PALE; t_s[4] <= "Legs & lungs";
            t_en[5] <= 1'b1; t_x[5] <= 12'sd56;  t_y[5] <= 12'sd124 - ((mode_ok && !md) ? $signed({4'd0, lift_sel}) : 12'sd0); t_sc[5] <= 2'd1; t_n[5] <= 7'd1;
            t_c[5] <= C_HOTD; t_s[5] <= "1";
            t_en[6] <= 1'b1; t_x[6] <= 12'sd356; t_y[6] <= 12'sd124 - ((mode_ok && md) ? $signed({4'd0, lift_sel}) : 12'sd0); t_sc[6] <= 2'd1; t_n[6] <= 7'd1;
            t_c[6] <= C_MINTD; t_s[6] <= "2";
            t_en[7] <= mode_ok && frame_cnt[4]; t_x[7] <= 12'sd236; t_y[7] <= 12'sd446; t_c[7] <= C_HOTD; t_n[7] <= 7'd21;
            t_s[7] <= "Press Play to confirm";
        end

        // ----------------------------------------------------------------
        if (char_scr) begin
            l_en[8] <= 1'b1; l_x[8] <= 12'sd64; l_y[8] <= 12'sd6; l_w[8] <= 10'd256; l_h[8] <= 8'd32;
            l_kx[8] <= 6'd16; l_ky[8] <= 6'd16; l_ay[8] <= {H_RACER, 5'd0};
            // big faces (4x); the side not chosen is dimmed in state 10
            l_en[2] <= 1'b1; l_x[2] <= 12'sd96;  l_y[2] <= 12'sd112 + ((char_ok && !c1 || state == S_CHAR_P2) ? bob : 12'sd0);
            l_kx[2] <= 6'd8; l_ky[2] <= 6'd8; l_ax[2] <= AX_FACE; l_ay[2] <= AY_FACE;
            l_dim[2] <= (state == S_CHAR_P1) && char_ok && c1;
            l_en[3] <= 1'b1; l_x[3] <= 12'sd416; l_y[3] <= 12'sd112 + ((char_ok && c1 || state == S_CHAR_P2) ? bob : 12'sd0);
            l_kx[3] <= 6'd8; l_ky[3] <= 6'd8; l_ax[3] <= AX_FACE + 8'd32; l_ay[3] <= AY_FACE;
            l_dim[3] <= (state == S_CHAR_P1) && char_ok && !c1;
            // name bubbles (1.5x)
            l_en[0] <= 1'b1; l_x[0] <= 12'sd63;  l_y[0] <= 12'sd256; l_w[0] <= 10'd128; l_kx[0] <= 6'd21; l_ky[0] <= 6'd21;
            l_ax[0] <= AX_JOEY;  l_ay[0] <= AY_NAME; l_dim[0] <= (state == S_CHAR_P1) && char_ok && c1;
            l_en[1] <= 1'b1; l_x[1] <= 12'sd383; l_y[1] <= 12'sd256; l_w[1] <= 10'd128; l_kx[1] <= 6'd21; l_ky[1] <= 6'd21;
            l_ax[1] <= AX_JUICE; l_ay[1] <= AY_NAME; l_dim[1] <= (state == S_CHAR_P1) && char_ok && !c1;
            // stat labels: left at x 30, right at x 350
            t_en[0] <= 1'b1; t_x[0] <= 12'sd30; t_y[0] <= 12'sd318; t_n[0] <= 7'd45;
            t_s[0] <= {"SPEED", "                                   ", "SPEED"};
            t_en[1] <= 1'b1; t_x[1] <= 12'sd30; t_y[1] <= 12'sd344; t_n[1] <= 7'd46;
            t_s[1] <= {"BRAINS", "                                  ", "BRAINS"};
            t_en[2] <= 1'b1; t_x[2] <= 12'sd30; t_y[2] <= 12'sd370; t_n[2] <= 7'd49;
            t_s[2] <= {"JUICINESS", "                               ", "JUICINESS"};
            // player tags above the faces
            if (state == S_CHAR_P1) begin
                t_en[3] <= char_ok; t_x[3] <= c1 ? 12'sd472 : 12'sd152; t_y[3] <= 12'sd78; t_n[3] <= 7'd2; t_s[3] <= "P1";
                t_en[5] <= 1'b1; t_x[5] <= 12'sd192; t_y[5] <= 12'sd442; t_n[5] <= 7'd32;
                t_s[5] <= "1 / 2 to switch  -  Play to lock";
            end else begin
                t_en[3] <= 1'b1; t_x[3] <= c1 ? 12'sd472 : 12'sd152; t_y[3] <= 12'sd78; t_n[3] <= 7'd2; t_s[3] <= "P1";
                t_en[4] <= 1'b1; t_x[4] <= c1 ? 12'sd152 : 12'sd472; t_y[4] <= 12'sd78; t_n[4] <= 7'd2; t_s[4] <= "P2";
                t_en[5] <= 1'b1; t_x[5] <= 12'sd220; t_y[5] <= 12'sd442; t_n[5] <= 7'd25;
                t_s[5] <= "P2: press Play to confirm";
            end
        end

        // ----------------------------------------------------------------
        if (op_scr && vs_on) begin
            // faces slide in from the sides (6x), names under them
            l_en[2] <= 1'b1; l_x[2] <= 12'sd48 - slide;  l_y[2] <= 12'sd92; l_kx[2] <= 6'd5; l_ky[2] <= 6'd5;
            l_ax[2] <= AX_FACE; l_ay[2] <= AY_FACE;
            l_en[3] <= 1'b1; l_x[3] <= 12'sd388 + slide; l_y[3] <= 12'sd92; l_kx[3] <= 6'd5; l_ky[3] <= 6'd5;
            l_ax[3] <= AX_FACE + 8'd32; l_ay[3] <= AY_FACE;
            l_en[0] <= 1'b1; l_x[0] <= 12'sd53 - slide;  l_y[0] <= 12'sd304; l_w[0] <= 10'd128; l_kx[0] <= 6'd21; l_ky[0] <= 6'd21;
            l_ax[0] <= AX_JOEY;  l_ay[0] <= AY_NAME;
            l_en[1] <= 1'b1; l_x[1] <= 12'sd393 + slide; l_y[1] <= 12'sd304; l_w[1] <= 10'd128; l_kx[1] <= 6'd21; l_ky[1] <= 6'd21;
            l_ax[1] <= AX_JUICE; l_ay[1] <= AY_NAME;
            // VS slams in
            l_en[8] <= (vs_t >= 8'd10); l_x[8] <= vs_x + vs_sh; l_y[8] <= vs_y - vs_sh; l_w[8] <= 10'd64; l_h[8] <= 8'd32;
            l_kx[8] <= tab_vs_k(vs_i); l_ky[8] <= tab_vs_k(vs_i); l_ay[8] <= {H_VS, 5'd0};
            t_en[0] <= 1'b1; t_x[0] <= 12'sd142 - slide; t_y[0] <= 12'sd64; t_n[0] <= 7'd2; t_s[0] <= c1 ? "P2" : "P1";
            t_en[1] <= 1'b1; t_x[1] <= 12'sd482 + slide; t_y[1] <= 12'sd64; t_n[1] <= 7'd2; t_s[1] <= c1 ? "P1" : "P2";
            t_en[2] <= (vs_t >= 8'd24); t_x[2] <= 12'sd236; t_y[2] <= 12'sd432; t_n[2] <= 7'd21;
            t_s[2] <= "Get ready to squeeze!";
        end else if (op_scr) begin
            l_en[8] <= 1'b1; l_x[8] <= 12'sd64; l_y[8] <= 12'sd4; l_w[8] <= 10'd256; l_h[8] <= 8'd32;
            l_kx[8] <= 6'd16; l_ky[8] <= 6'd16; l_ay[8] <= {H_BLEND, 5'd0};
            // fruits (2x) on the counter; the chosen one hops
            l_en[0] <= 1'b1; l_x[0] <= 12'sd36;  l_y[0] <= 12'sd262 - ((op_sel && op_reg == 2'd0) ? (12'sd8 + bob) : 12'sd0);
            l_kx[0] <= 6'd16; l_ky[0] <= 6'd16; l_ax[0] <= AX_FRUIT;          l_ay[0] <= 9'd0;
            l_en[1] <= 1'b1; l_x[1] <= 12'sd132; l_y[1] <= 12'sd262 - ((op_sel && op_reg == 2'd1) ? (12'sd8 + bob) : 12'sd0);
            l_kx[1] <= 6'd16; l_ky[1] <= 6'd16; l_ax[1] <= AX_FRUIT + 8'd32;  l_ay[1] <= 9'd0;
            l_en[2] <= 1'b1; l_x[2] <= 12'sd436; l_y[2] <= 12'sd262 - ((op_sel && op_reg == 2'd2) ? (12'sd8 + bob) : 12'sd0);
            l_kx[2] <= 6'd16; l_ky[2] <= 6'd16; l_ax[2] <= AX_FRUIT + 8'd64;  l_ay[2] <= 9'd0;
            l_en[3] <= 1'b1; l_x[3] <= 12'sd536; l_y[3] <= 12'sd262 - ((op_sel && op_reg == 2'd3) ? (12'sd8 + bob) : 12'sd0);
            l_kx[3] <= 6'd16; l_ky[3] <= 6'd16; l_ax[3] <= AX_FRUIT + 8'd96;  l_ay[3] <= 9'd0;
            // badge (2/3 size)
            l_en[7] <= 1'b1; l_x[7] <= 12'sd458; l_y[7] <= 12'sd440; l_w[7] <= 10'd256; l_h[7] <= 8'd48;
            l_kx[7] <= 6'd48; l_ky[7] <= 6'd48; l_ax[7] <= 8'd0; l_ay[7] <= AY_BADGE;
            if (state == S_OP_SELECT) begin
                t_en[0] <= 1'b1; t_x[0] <= 12'sd224; t_y[0] <= 12'sd70; t_c[0] <= C_INK; t_n[0] <= 7'd24;
                t_s[0] <= "P1: press 1-4, then Play";
            end else begin
                t_en[0] <= 1'b1; t_y[0] <= 12'sd70; t_c[0] <= C_INK;
                case (op_reg)
                    2'd0: begin t_x[0] <= 12'sd216; t_n[0] <= 7'd26; t_s[0] <= "Apple addition - blending!"; end
                    2'd1: begin t_x[0] <= 12'sd204; t_n[0] <= 7'd29; t_s[0] <= "Berry subtraction - blending!"; end
                    2'd2: begin t_x[0] <= 12'sd192; t_n[0] <= 7'd32; t_s[0] <= "Mango multiplication - blending!"; end
                    default: begin t_x[0] <= 12'sd212; t_n[0] <= 7'd27; t_s[0] <= "Dragon division - blending!"; end
                endcase
                t_en[8] <= 1'b1; t_x[8] <= 12'sd304; t_y[8] <= 12'sd432; t_sc[8] <= 2'd1; t_n[8] <= 7'd2; t_s[8] <= sec_s;
            end
            t_en[2] <= 1'b1; t_x[2] <= 12'sd40;  t_y[2] <= 12'sd346; t_c[2] <= C_INK; t_n[2] <= 7'd19;
            t_s[2] <= "1 Apple     2 Berry";
            t_en[3] <= 1'b1; t_x[3] <= 12'sd440; t_y[3] <= 12'sd346; t_c[3] <= C_INK; t_n[3] <= 7'd20;
            t_s[3] <= "3 Mango     4 Dragon";
            t_en[4] <= 1'b1; t_x[4] <= 12'sd48;  t_y[4] <= 12'sd366; t_c[4] <= C_HOTD; t_n[4] <= 7'd17;
            t_s[4] <= "ADD +       SUB -";
            t_en[5] <= 1'b1; t_x[5] <= 12'sd448; t_y[5] <= 12'sd366; t_c[5] <= C_HOTD; t_n[5] <= 7'd17;
            t_s[5] <= {"MUL ", 8'h7F, "       DIV ", 8'h5C};
            t_en[6] <= op_sel; t_x[6] <= 12'sd304 + ((state == S_OP_WAIT) ? (bob >>> 1) : 12'sd0); t_y[6] <= 12'sd168; t_sc[6] <= 2'd2; t_n[6] <= 7'd1;
            t_s[6] <= sym;
            t_en[7] <= 1'b1; t_x[7] <= 12'sd312 + ((state == S_OP_WAIT) ? (bob >>> 1) : 12'sd0); t_y[7] <= 12'sd304; t_sc[7] <= 2'd1; t_n[7] <= 7'd1;
            t_s[7] <= op_sel ? sym : "?";
        end

        // ----------------------------------------------------------------
        if (ph_race) begin
            // racers
            l_en[0] <= 1'b1; l_x[0] <= $signed({2'b00, p1_x}) + shx; l_y[0] <= $signed({2'b00, top1}) + shy;
            l_en[1] <= 1'b1; l_x[1] <= $signed({2'b00, p2_x}) + shx; l_y[1] <= $signed({2'b00, top2}) + shy;
            l_kx[0] <= 6'd16; l_ky[0] <= 6'd16; l_kx[1] <= 6'd16; l_ky[1] <= 6'd16;
            l_pnt[0] <= c1 ? 2'd2 : 2'd1; l_pnt[1] <= c2 ? 2'd2 : 2'd1;
            if (!md) begin
                l_w[0] <= 10'd64; l_h[0] <= 8'd32; l_ax[0] <= AX_CAR; l_ay[0] <= AY_CAR;
                l_w[1] <= 10'd64; l_h[1] <= 8'd32; l_ax[1] <= AX_CAR; l_ay[1] <= AY_CAR;
                // drivers' faces in the cockpits (behind the car bodies)
                l_en[2] <= 1'b1; l_x[2] <= $signed({2'b00, p1_x}) + 12'sd52 + shx; l_y[2] <= $signed({2'b00, top1}) - 12'sd8 + shy;
                l_ax[2] <= c1 ? 8'd32 : 8'd0; l_ay[2] <= AY_FACE;
                l_en[3] <= 1'b1; l_x[3] <= $signed({2'b00, p2_x}) + 12'sd52 + shx; l_y[3] <= $signed({2'b00, top2}) - 12'sd8 + shy;
                l_ax[3] <= c2 ? 8'd32 : 8'd0; l_ay[3] <= AY_FACE;
            end else begin
                l_w[0] <= 10'd32; l_h[0] <= 8'd48; l_ax[0] <= {c1, run_fr1[1:0], 5'd0}; l_ay[0] <= AY_RUN;
                l_w[1] <= 10'd32; l_h[1] <= 8'd48; l_ax[1] <= {c2, run_fr2[1:0], 5'd0}; l_ay[1] <= AY_RUN;
            end
            // progress icons on the straw
            l_en[4] <= ph_race && !ph_wipe; l_x[4] <= $signed({2'b00, prog1}); l_y[4] <= 12'sd404; l_ax[4] <= c1 ? 8'd32 : 8'd0; l_ay[4] <= AY_FACE;
            l_en[5] <= ph_race && !ph_wipe; l_x[5] <= $signed({2'b00, prog2}); l_y[5] <= 12'sd446; l_ax[5] <= c2 ? 8'd32 : 8'd0; l_ay[5] <= AY_FACE;
            // timer cup
            l_en[6] <= !result; l_x[6] <= 12'sd586; l_y[6] <= 12'sd16; l_h[6] <= 8'd48; l_ax[6] <= AX_CUP; l_ay[6] <= 9'd32;
            l_pnt[6] <= (sec_left <= 4'd3) ? 2'd3 : 2'd1; l_liq[6] <= 6'd46 - cup_lvl;
            // scrolling banner on the grandstand
            l_en[7] <= 1'b1; l_wrap[7] <= 1'b1; l_x[7] <= -$signed({3'b000, scroll[9:1]}); l_y[7] <= 12'sd192 + shy;
            l_w[7] <= 10'd512; l_h[7] <= 8'd16; l_ax[7] <= 8'd0; l_ay[7] <= AY_BAN;
            // GO! when the race starts, PHOTO FINISH after the line
            l_en[8] <= (susp && st_t < 8'd45) || ph_photo; l_x[8] <= 12'sd64; l_w[8] <= 10'd256; l_h[8] <= 8'd32;
            l_kx[8] <= 6'd16; l_ky[8] <= 6'd16;
            l_y[8] <= ph_photo ? photo_y : 12'sd146 - $signed({4'd0, 8'd60 - {go_i[3:0], 2'b00}}) + 12'sd0;
            l_ay[8] <= ph_photo ? {H_PHOTO, 5'd0} : {H_GO, 5'd0};

            // ---- HUD text (hidden from the photo finish on) ----
            if (!(res_x && rt >= 8'd2)) begin
                t_en[0] <= 1'b1; t_x[0] <= 12'sd28; t_y[0] <= 12'sd14; t_c[0] <= C_PINK;
                case (state)
                    S_OP1:    begin t_n[0] <= 7'd19; t_s[0] <= "P1: enter operand 1"; end
                    S_OP2:    if (err_flag) begin t_n[0] <= 7'd18; t_c[0] <= C_RED; t_s[0] <= "Invalid! Try again"; end
                              else begin t_n[0] <= 7'd19; t_s[0] <= "P1: enter operand 2"; end
                    S_ANSWER: begin t_n[0] <= 7'd20; t_s[0] <= "P2: enter the answer"; end
                    S_SUSPENSE: begin t_n[0] <= 7'd33;
                                t_s[0] <= md ? "Smoothie Sprint  -  answer locked" : "Juice Grand Prix -  answer locked"; end
                    default:  begin t_n[0] <= 7'd13; t_s[0] <= "Final sprint!"; end
                endcase
                t_en[1] <= 1'b1; t_x[1] <= 12'sd76; t_y[1] <= 12'sd36; t_sc[1] <= 2'd2; t_n[1] <= 7'd14;
                t_s[1] <= eqn;
                t_en[2] <= !result; t_x[2] <= 12'sd586; t_y[2] <= 12'sd68; t_sc[2] <= 2'd1; t_n[2] <= 7'd2;
                t_c[2] <= (sec_left <= 4'd3) ? C_PINK : C_WHITE; t_s[2] <= sec_s;
                t_en[3] <= chal; t_x[3] <= 12'sd320; t_y[3] <= 12'sd102; t_c[3] <= C_GREY; t_n[3] <= 7'd31;
                t_s[3] <= "0-9 type   Play ok   Return del";
                t_en[4] <= 1'b1; t_x[4] <= 12'sd18 + shx; t_y[4] <= 12'sd228 + shy; t_n[4] <= 7'd8; t_s[4] <= {"P1 ", nm1};
                t_en[5] <= 1'b1; t_x[5] <= 12'sd18 + shx; t_y[5] <= 12'sd372 + shy; t_n[5] <= 7'd8; t_s[5] <= {"P2 ", nm2};
                if (state == S_ANSWER) begin
                    t_en[6] <= 1'b1; t_x[6] <= 12'sd28; t_y[6] <= 12'sd130;
                    if (boost_used && boost_t < 6'd48) begin
                        t_n[6] <= 7'd11; t_c[6] <= frame_cnt[2] ? C_MINT : C_WHITE; t_s[6] <= "BOOST! +10s";
                    end else if (boost_used) begin
                        t_n[6] <= 7'd10; t_c[6] <= C_GREY; t_s[6] <= "Boost used";
                    end else begin
                        t_n[6] <= 7'd12; t_c[6] <= C_LPINK; t_s[6] <= "Piano boost:";
                    end
                    t_en[7] <= 1'b1; t_x[7] <= 12'sd172 + ((wrong_t < 4'd8) ? (wrong_t[0] ? 12'sd4 : -12'sd4) : 12'sd0);
                    t_y[7] <= 12'sd130; t_n[7] <= 7'd16; t_c[7] <= boost_used ? C_GREY : C_WHITE;
                    t_s[7] <= {m1, "    ", m2, "    ", m3, "    ", m4};
                end
            end
        end

        // ----------------------------------------------------------------
        if (ph_card) begin
            // winner's face on the card (3x), loser squeezed in the corner (2x)
            l_en[2] <= 1'b1; l_x[2] <= 12'sd274; l_y[2] <= card_y + 12'sd44; l_kx[2] <= 6'd11; l_ky[2] <= 6'd11;
            l_ax[2] <= win_char ? 8'd32 : 8'd0; l_ay[2] <= AY_FACE;
            l_en[3] <= 1'b1; l_x[3] <= 12'sd40; l_y[3] <= 12'sd462 - $signed({2'b00, sq_h}); l_kx[3] <= 6'd16; l_ky[3] <= sq_k;
            l_ax[3] <= win_char ? 8'd64 : 8'd96; l_ay[3] <= AY_FACE;
            l_en[7] <= 1'b1; l_x[7] <= 12'sd372; l_y[7] <= 12'sd424; l_w[7] <= 10'd256; l_h[7] <= 8'd48;
            l_ax[7] <= 8'd0; l_ay[7] <= AY_BADGE;
            l_en[8] <= 1'b1; l_x[8] <= 12'sd64; l_y[8] <= card_y - 12'sd76; l_w[8] <= 10'd256; l_h[8] <= 8'd32;
            l_kx[8] <= 6'd16; l_ky[8] <= 6'd16;
            l_ay[8] <= champ ? {H_CHAMP, 5'd0} : win_char ? {H_JUICEW, 5'd0} : {H_JOEYW, 5'd0};
            // card text
            t_en[0] <= 1'b1; t_x[0] <= champ ? 12'sd240 : 12'sd184; t_y[0] <= card_y + 12'sd164; t_sc[0] <= 2'd1; t_c[0] <= C_HOTD;
            t_n[0] <= champ ? 7'd10 : 7'd17; t_s[0] <= champ ? "First to 3" : "Freshly squeezed!";
            t_en[1] <= 1'b1; t_y[1] <= card_y + 12'sd202;
            case (outcome)
                2'd0: begin t_x[1] <= 12'sd236; t_n[1] <= 7'd21; t_c[1] <= C_MINTD; t_s[1] <= {"P2 said ", ans_s, " - right!"}; end
                2'd1: begin t_x[1] <= 12'sd236; t_n[1] <= 7'd21; t_c[1] <= C_RED;   t_s[1] <= {"P2 said ", ans_s, " - wrong!"}; end
                2'd2: begin t_x[1] <= 12'sd244; t_n[1] <= 7'd19; t_c[1] <= C_RED;   t_s[1] <= "P1 ran out of time!"; end
                default: begin t_x[1] <= 12'sd244; t_n[1] <= 7'd19; t_c[1] <= C_RED; t_s[1] <= "P2 ran out of time!"; end
            endcase
            t_en[2] <= (outcome != 2'd2); t_x[2] <= 12'sd240; t_y[2] <= card_y + 12'sd218; t_c[2] <= C_INK; t_n[2] <= 7'd20;
            t_s[2] <= {"Correct answer: ", res_s};
            t_en[3] <= 1'b1; t_x[3] <= 12'sd201; t_y[3] <= card_y + 12'sd246; t_n[3] <= 7'd6; t_s[3] <= {"Joey ", scj1};
            t_en[4] <= 1'b1; t_x[4] <= 12'sd387; t_y[4] <= card_y + 12'sd246; t_n[4] <= 7'd7; t_s[4] <= {"Juice ", scu1};
            t_en[5] <= (rt >= 8'd60); t_x[5] <= 12'sd112; t_y[5] <= 12'sd412; t_c[5] <= C_PINK; t_n[5] <= 7'd9; t_s[5] <= "Squeezed!";
            t_en[6] <= (rt >= 8'd60); t_x[6] <= 12'sd220; t_y[6] <= 12'sd454; t_c[6] <= C_WHITE; t_n[6] <= 7'd17; t_s[6] <= "KEY0 = next round";
        end
    end

    // =====================================================================
    // STAGE 0 - text slots -> one font lookup
    // =====================================================================
    wire [NT-1:0] th;
    wire [7:0]    tcode [0:NT-1];
    wire [3:0]    trow  [0:NT-1];
    wire [2:0]    tcol  [0:NT-1];
    genvar g;
    generate
        for (g = 0; g < NT; g = g + 1) begin : TS
            jj_text #(.LEN(TL)) u_t (.X(X), .Y(Y), .en(t_en[g]), .x0(t_x[g]), .y0(t_y[g]), .scale(t_sc[g]),
                                     .n(t_n[g]), .str(t_s[g]), .hit(th[g]), .code(tcode[g]), .frow(trow[g]), .fcol(tcol[g]));
        end
    endgenerate

    reg       t_hit; reg [7:0] t_code, t_col; reg [3:0] t_row; reg [2:0] t_fc;
    integer k;
    always @(*) begin
        t_hit = 1'b0; t_code = 8'h20; t_row = 4'd0; t_fc = 3'd0; t_col = C_WHITE;
        for (k = NT - 1; k >= 0; k = k - 1)
            if (th[k]) begin t_hit = 1'b1; t_code = tcode[k]; t_row = trow[k]; t_fc = tcol[k]; t_col = t_c[k]; end
    end
    wire [6:0]  gidx = (t_code >= 8'd32 && t_code < 8'd128) ? t_code[6:0] - 7'd32 : 7'd0;
    wire [10:0] font_addr = {gidx, t_row};

    // =====================================================================
    // STAGE 0 - sprite layers -> ROM addresses
    // =====================================================================
    wire [NL-1:0] l_in;
    wire [15:0]   l_addr [0:NL-1];       // atlas {row, col} / heading {id,row,col} (low 16 bits)
    wire [16:0]   h_addr [0:NL-1];
    wire [NL-1:0] l_wet;                 // cup: pixel below the liquid line
    generate
        for (g = 0; g < NL; g = g + 1) begin : LY
            wire signed [11:0] dx = X - l_x[g];
            wire signed [11:0] dy = Y - l_y[g];
            wire [16:0] sxw = dx[10:0] * l_kx[g];
            wire [16:0] syw = dy[10:0] * l_ky[g];
            wire [11:0] sx = sxw[16:5];
            wire [11:0] sy = syw[16:5];
            wire inx = l_wrap[g] ? 1'b1 : (!dx[11] && sx < {2'b00, l_w[g]});
            wire iny = !dy[11] && sy < {4'b0000, l_h[g]};
            assign l_in[g] = l_en[g] && inx && iny;
            wire [8:0] row = l_ay[g] + sy[8:0] + ((l_wrap[g] && sx[8]) ? 9'd16 : 9'd0);
            assign l_addr[g] = {row[7:0], l_ax[g] + sx[7:0]};
            assign h_addr[g] = {row[8:0], sx[7:0]};
            assign l_wet[g]  = (sy[5:0] >= l_liq[g]);
        end
    endgenerate

    // 4 atlas ports: (L0,L1) (L2,L3) (L4,L5) (L6,L7) - the two layers of a
    // port never overlap on screen, so one read per port is enough.
    wire [15:0] pa0 = l_in[0] ? l_addr[0] : l_addr[1];
    wire [15:0] pa1 = l_in[2] ? l_addr[2] : l_addr[3];
    wire [15:0] pa2 = l_in[4] ? l_addr[4] : l_addr[5];
    wire [15:0] pa3 = l_in[6] ? l_addr[6] : l_addr[7];

    // =====================================================================
    // STAGE 0 - procedural background, per screen
    // =====================================================================
    // shaken coordinates for the race scene
    wire signed [11:0] XR = X - shx;
    wire signed [11:0] YR = Y - shy;
    wire [9:0] xr = XR[9:0];
    wire [9:0] yr = YR[9:0];

    // ---- pink sky gradient (dithered) ----
    wire [3:0] bay = bayer(x[1:0], y[1:0]);
    function [7:0] sky_step;
        input [2:0] s;
        case (s)
            3'd0: sky_step = 8'hEE; 3'd1: sky_step = 8'hF2; 3'd2: sky_step = 8'hF6;
            3'd3: sky_step = 8'hF7; 3'd4: sky_step = 8'hFB; default: sky_step = 8'hFF;
        endcase
    endfunction
    wire [2:0] sk_s  = yr[7:5];
    wire       sk_up = (yr[4:1] > bay);
    wire [7:0] sky_c = sky_step(sk_up ? sk_s + 3'd1 : sk_s);
    // title: taller gradient
    wire [2:0] tk_s  = y[8:6];
    wire       tk_up = (y[5:2] > bay);
    wire [7:0] tsky_c = sky_step(tk_up ? tk_s + 3'd1 : tk_s);

    // ---- skyline (parallax 1/4) ----
    wire [9:0] skx   = xr + {2'b00, scroll[9:2]};
    wire [4:0] bcol  = skx[9:5];
    wire [11:0] bh   = hash({3'd0, bcol}, 8'd77);
    wire [7:0] bhgt  = 8'd28 + {3'd0, bh[3:0], 1'b0} + {2'd0, bh[5:4], 3'd0};
    wire       in_bld = (skx[4:0] >= 5'd2) && (skx[4:0] <= 5'd28);
    function bld_px;   // building at (px, py) with ground at gy
        input [9:0] py, gy; input [7:0] hgt; input inb;
        bld_px = inb && (py < gy) && (py + {2'b00, hgt} >= gy);
    endfunction
    wire bld_win = (skx[2:0] >= 3'd3) && (skx[2:0] <= 3'd5) && (yr[3:0] >= 4'd4) && (yr[3:0] <= 4'd8);

    // ---- crowd in the grandstand (parallax 1/2) ----
    wire [9:0] crx   = xr + {1'b0, scroll[9:1]};
    wire [11:0] ch   = hash(crx[9:2], {2'b00, yr[7:2]});
    wire       c_bob = ch[6] & (ch[7] ^ frame_cnt[4]);
    wire [1:0] c_ly  = c_bob ? yr[1:0] + 2'd1 : yr[1:0];
    wire       c_head = (ch[2:0] < 3'd3) && (crx[1:0] == 2'd1 || crx[1:0] == 2'd2) && (c_ly == 2'd1 || c_ly == 2'd2);
    reg  [7:0] c_col;
    always @(*)
        case (ch[4:2])
            3'd0: c_col = C_HOT;  3'd1: c_col = C_WHITE; 3'd2: c_col = C_PINK; 3'd3: c_col = C_LPINK;
            3'd4: c_col = C_GREY; 3'd5: c_col = C_HOT;   3'd6: c_col = C_WHITE; default: c_col = C_MINT;
        endcase
    wire c_flash = (ch[11:5] == {frame_cnt[7:2], 1'b1});

    // ---- track (scrolling) ----
    wire [9:0] xs    = xr + scroll;
    wire [7:0] grh   = xs[7:0] ^ {yr[2:0], yr[7:3]} ^ (yr[7:0] * 8'd37);
    reg  [7:0] trk_c;
    always @(*) begin
        if (yr >= 10'd400)                                  // grass
            trk_c = (xs[4] ^ yr[3]) ? C_GRASS : C_GRASD;
        else if (!md) begin                                 // F1 asphalt
            if (yr < 10'd216 || yr >= 10'd392)              trk_c = xs[4] ? C_KERB : C_WHITE;
            else if (yr >= 10'd300 && yr < 10'd304 && !xs[5]) trk_c = C_WHITE;
            else if (grh[4:0] == 5'd0)                      trk_c = C_ASPHD;
            else if (grh[4:0] == 5'd9)                      trk_c = C_ASPHL;
            else                                            trk_c = C_ASPH;
        end else begin                                      // running tartan
            if ((yr >= 10'd208 && yr < 10'd211) || (yr >= 10'd300 && yr < 10'd303) || (yr >= 10'd395 && yr < 10'd398))
                trk_c = C_WHITE;
            else if (grh[3:0] == 4'd0) trk_c = C_TARTD;
            else                       trk_c = C_TART;
        end
    end
    wire fin_l = result && (xr >= 10'd520) && (xr < 10'd536) && (yr >= 10'd208) && (yr < 10'd400);

    // ---- racer shadows and speed lines ----
    function shadow_px;                 // flat ellipse under a racer
        input signed [11:0] px, py, rx, ry;   // rx = left edge, ry = shadow centre row
        input wide;
        reg signed [11:0] dx, dy; reg [10:0] adx, ady; reg [7:0] hw;
        begin
            dy = py - ry; ady = absv(dy);
            dx = px - rx - (wide ? 12'sd64 : 12'sd32); adx = absv(dx);
            case (ady[2:0])
                3'd0: hw = wide ? 8'd56 : 8'd24; 3'd1: hw = wide ? 8'd55 : 8'd23; 3'd2: hw = wide ? 8'd51 : 8'd22;
                3'd3: hw = wide ? 8'd45 : 8'd19; 3'd4: hw = wide ? 8'd34 : 8'd14; default: hw = 8'd0;
            endcase
            shadow_px = (ady <= 11'd4) && (adx < {3'd0, hw});
        end
    endfunction
    wire sh1 = shadow_px(XR, YR, $signed({2'b00, p1_x}), $signed({2'b00, top1 + rh - 10'd2}), !md);
    wire sh2 = shadow_px(XR, YR, $signed({2'b00, p2_x}), $signed({2'b00, top2 + rh - 10'd2}), !md);

    wire [7:0] lh  = (yr[7:0] * 8'd29) ^ {frame_cnt[7:1], 1'b0};
    wire [7:0] spd_len = 8'd18 + {2'd0, lh[6:3], 2'd0};
    function spd_px;
        input [9:0] px, py, rx, rtop, rhh; input mov; input [7:0] len; input [2:0] lsel;
        spd_px = mov && (lsel == 3'd0) && (py > rtop + 10'd8) && (py < rtop + rhh - 10'd10) &&
                 (px + 10'd8 < rx) && (px + 10'd8 + {2'b00, len} >= rx);
    endfunction
    wire sp1 = spd_px(xr, yr, p1_x, top1, rh, p1_moving, spd_len, lh[2:0]);
    wire sp2 = spd_px(xr, yr, p2_x, top2, rh, p2_moving, spd_len, lh[2:0]);

    // loser's brake smoke in the sprint
    wire [9:0] lx_  = winner_p2 ? p1_x : p2_x;
    wire [9:0] ltop = winner_p2 ? top1 : top2;
    wire       l_mv = winner_p2 ? p1_moving : p2_moving;
    function puff;
        input signed [11:0] px, py, cx, cy; input [3:0] r;
        puff = (absv(px - cx) + absv(py - cy)) <= {7'd0, r};
    endfunction
    wire [3:0] pr0 = 4'd4 + {1'b0, frame_cnt[2:0]} - (frame_cnt[2] ? 4'd2 : 4'd0);
    wire smoke = result && !crossed && l_mv &&
                 (puff(XR, YR, $signed({2'b00, lx_}) - 12'sd8,  $signed({2'b00, ltop + rh}) - 12'sd10, pr0) ||
                  puff(XR, YR, $signed({2'b00, lx_}) - 12'sd20, $signed({2'b00, ltop + rh}) - 12'sd14, pr0 + 4'd2) ||
                  puff(XR, YR, $signed({2'b00, lx_}) - 12'sd34, $signed({2'b00, ltop + rh}) - 12'sd18, pr0 + 4'd3));

    // ---- HUD panel, lane pills, straw, piano strip ----
    wire hud_tall = (state == S_ANSWER);
    wire signed [11:0] hud_b = hud_tall ? 12'sd156 : 12'sd124;
    wire hud_sh  = rr_in(XR, YR, 12'sd16, 12'sd14, 12'sd636, hud_b + 12'sd6, 5'd18);
    wire hud_out = rr_in(XR, YR, 12'sd10, 12'sd8,  12'sd630, hud_b, 5'd18);
    wire hud_in  = rr_in(XR, YR, 12'sd14, 12'sd12, 12'sd626, hud_b - 12'sd4, 5'd14);
    function pill;
        input signed [11:0] px, py, x0, y0, x1, y1;
        pill = rr_in(px, py, x0, y0, x1, y1, 5'd12);
    endfunction
    wire lt1o = pill(XR, YR, 12'sd6, 12'sd224, 12'sd118, 12'sd250);
    wire lt1i = pill(XR, YR, 12'sd8, 12'sd226, 12'sd116, 12'sd248);
    wire lt2o = pill(XR, YR, 12'sd6, 12'sd368, 12'sd118, 12'sd394);
    wire lt2i = pill(XR, YR, 12'sd8, 12'sd370, 12'sd116, 12'sd392);
    wire stro = rr_in(X, Y, 12'sd20, 12'sd436, 12'sd620, 12'sd470, 5'd16);
    wire stri = rr_in(X, Y, 12'sd22, 12'sd438, 12'sd618, 12'sd468, 5'd14);
    wire strs = (x >= 10'd30) && (x < 10'd600) && (y >= 10'd446) && (y < 10'd460) && !x[3];
    wire strc = (x >= 10'd600) && (x < 10'd606) && (y >= 10'd440) && (y < 10'd466);
    // piano strip: 4 note chips and a 7-key keyboard
    wire signed [11:0] chip_sh = (wrong_t < 4'd8) ? (wrong_t[0] ? 12'sd4 : -12'sd4) : 12'sd0;
    wire [9:0] chx = x - 10'd160 - chip_sh[9:0];
    wire [2:0] chip_i = chx[8:3] / 5;                       // 40 px pitch (constant divide on 6 bits)
    wire [5:0] chip_o = chx[8:3] - {chip_i, 2'b00} - {3'd0, chip_i};
    wire in_chip = hud_tall && (chx < 10'd160) && (chip_o < 6'd4) && (y >= 10'd126) && (y < 10'd150);
    wire [9:0] kbx = x - 10'd360;
    wire [2:0] key_i = (kbx < 10'd22) ? 3'd0 : (kbx < 10'd44) ? 3'd1 : (kbx < 10'd66) ? 3'd2 :
                       (kbx < 10'd88) ? 3'd3 : (kbx < 10'd110) ? 3'd4 : (kbx < 10'd132) ? 3'd5 : 3'd6;
    wire in_kb   = hud_tall && (kbx < 10'd154) && (y >= 10'd124) && (y < 10'd152);
    wire kb_gap  = (kbx - {2'd0, key_i, 4'd0} - {4'd0, key_i, 2'd0} - {5'd0, key_i, 1'b0}) >= 10'd20;
    wire [9:0] kb_off = kbx - {2'd0, key_i, 4'd0} - {4'd0, key_i, 2'd0} - {5'd0, key_i, 1'b0};   // 0..21 in a key
    // black keys after C D F G A: right edge of those keys + left edge of the next
    wire kb_blk  = (y < 10'd140) && (((kb_off >= 10'd16) && (key_i != 3'd2) && (key_i != 3'd6)) ||
                                     ((kb_off < 10'd5) && (key_i != 3'd0) && (key_i != 3'd3)));
    wire kb_next = !boost_used && (next_key != 3'd0) && (key_i == next_key - 3'd1) && frame_cnt[3];

    // ---- race background ----
    reg [7:0] bg_race;
    always @(*) begin
        if (yr < 10'd150) begin
            bg_race = sky_c;
            if (bld_px(yr, 10'd150, bhgt, in_bld)) bg_race = bld_win ? C_WIN : C_SKYL;
        end else if (yr < 10'd192) begin
            bg_race = (yr[2:0] == 3'd0) ? C_STANDL : C_STAND;
            if (c_head) bg_race = c_flash ? C_WHITE : c_col;
        end else if (yr < 10'd208)
            bg_race = C_INK;                                   // banner row (sprite on top)
        else
            bg_race = trk_c;
        if (fin_l) bg_race = (x[3] ^ y[3]) ? C_WHITE : C_BLACK;
        if (sh1 || sh2) bg_race = C_SHADE;
        if (sp1 || sp2) bg_race = C_STREAK;
        if (smoke) bg_race = C_GLASS;
        // HUD
        if (hud_sh && !hud_out) bg_race = C_BLACK;
        if (hud_out) bg_race = hud_in ? C_INK : C_HOT;
        if (in_chip) bg_race = (chip_i < seq_pos) ? C_MINTD : (chip_i == seq_pos && !boost_used && frame_cnt[3]) ? C_HOT :
                               boost_used ? C_DGREY : C_HOTD;
        if (in_kb) bg_race = kb_gap ? C_INK : kb_blk ? C_BLACK : kb_next ? C_HOT : C_WHITE;
        // lane pills
        if (lt1o) bg_race = lt1i ? (c1 ? C_MINTD : C_HOTD) : C_WHITE;
        if (lt2o) bg_race = lt2i ? (c2 ? C_MINTD : C_HOTD) : C_WHITE;
        // progress straw
        if (stro) bg_race = stri ? (strs ? C_HOT : strc ? C_WHITE : C_INK) : C_WHITE;
    end

    // ---- title background ----
    wire signed [11:0] rdx = X - 12'sd320, rdy = Y - 12'sd200;
    wire t_ray = ray16(rdx, rdy);
    reg [7:0] bg_title;
    always @(*) begin
        if (y < 10'd270) begin
            bg_title = tsky_c;
            if (t_ray && y < 10'd230) bg_title = mix50(tsky_c, C_WHITE);
            if (bld_px(y, 10'd270, bhgt + 8'd10, in_bld)) bg_title = bld_win ? C_WIN : C_SKYL;
        end else if (y < 10'd370) begin
            if (y < 10'd276 || y >= 10'd364) bg_title = x[4] ? C_KERB : C_WHITE;
            else if (y >= 10'd318 && y < 10'd322 && !x[5]) bg_title = C_WHITE;
            else bg_title = (grh[4:0] == 5'd0) ? C_ASPHD : C_ASPH;
        end else
            bg_title = C_INK;
        if (shadow_px(X, Y, 12'sd80, 12'sd352, 1'b1) || shadow_px(X, Y, 12'sd432, 12'sd352, 1'b1)) bg_title = C_SHADE;
    end

    // ---- dotted pink background (track select, blend) ----
    wire [9:0] dox = x + {2'b00, frame_cnt[7:0]};
    wire dot = (dox[4:0] >= 5'd10) && (dox[4:0] < 5'd15) && (y[4:0] >= 5'd10) && (y[4:0] < 5'd15) &&
               !((dox[4:0] == 5'd10 || dox[4:0] == 5'd14) && (y[4:0] == 5'd10 || y[4:0] == 5'd14));

    // ---- track select: two cards with mini tracks ----
    wire        sel_l = mode_ok && !md, sel_r = mode_ok && md;
    wire signed [11:0] cl_y = 12'sd110 - (sel_l ? $signed({4'd0, lift_sel}) : 12'sd0);
    wire signed [11:0] cr_y = 12'sd110 - (sel_r ? $signed({4'd0, lift_sel}) : 12'sd0);
    wire on_r   = (x >= 10'd320);
    wire signed [11:0] cx0 = on_r ? 12'sd340 : 12'sd40;
    wire signed [11:0] cy0 = on_r ? cr_y : cl_y;
    wire        csel = on_r ? sel_r : sel_l;
    wire        cdim = mode_ok && !csel;
    wire card_sh = rr_in(X, Y, cx0 + 12'sd8, cy0 + 12'sd8, cx0 + 12'sd268, cy0 + 12'sd308, 5'd22);
    wire card_o  = rr_in(X, Y, cx0, cy0, cx0 + 12'sd260, cy0 + 12'sd300, 5'd22);
    wire card_i  = rr_in(X, Y, cx0 + 12'sd5, cy0 + 12'sd5, cx0 + 12'sd255, cy0 + 12'sd295, 5'd18);
    wire card_p  = pill(X, Y, cx0 + 12'sd20, cy0 + 12'sd222, cx0 + 12'sd240, cy0 + 12'sd276);
    wire card_pi = rr_in(X, Y, cx0 + 12'sd23, cy0 + 12'sd225, cx0 + 12'sd237, cy0 + 12'sd273, 5'd10);
    // ellipses: (dx/a)^2 + (dy/b)^2 <= 1  ->  dx^2 b^2 + dy^2 a^2 <= a^2 b^2
    wire signed [11:0] ex = X - (cx0 + 12'sd130);
    wire signed [11:0] ey = Y - (cy0 + 12'sd118);
    wire [10:0] aex = absv(ex), aey = absv(ey);
    wire [13:0] ex2 = aex[6:0] * aex[6:0];
    wire [13:0] ey2 = aey[6:0] * aey[6:0];
    wire near_e = (aex < 11'd110) && (aey < 11'd80);
    wire e_out  = near_e && (ex2 * 27'd5476 + ey2 * 27'd10816 <= 27'd59228416);   // a 104, b 74
    wire e_in   = near_e && (ex2 * 27'd1764 + ey2 * 27'd4900  <= 27'd8643600);    // a 70, b 42
    wire e_ln1  = near_e && (ex2 * 27'd3364 + ey2 * 27'd7744  <= 27'd26050816);   // a 88, b 58
    wire e_ln0  = near_e && (ex2 * 27'd3136 + ey2 * 27'd7396  <= 27'd23193856);   // a 86, b 56
    wire e_start = (aex < 11'd4) && (ey >= 12'sd42) && (ey < 12'sd74);
    // lapping dots: angle advances every frame (faster on the chosen card)
    reg [7:0] lap_l, lap_r;
    initial begin lap_l = 8'd0; lap_r = 8'd0; end
    always @(posedge clk) if (ft) begin
        lap_l <= lap_l + (sel_l ? 8'd3 : 8'd1);
        lap_r <= lap_r + (sel_r ? 8'd3 : 8'd1);
    end
    wire [7:0] lap  = on_r ? lap_r : lap_l;
    function signed [11:0] cosv;   // a * cos(phase), a given as 8 bits
        input [5:0] ph; input [7:0] a;
        reg signed [5:0] s; reg signed [15:0] p;
        begin s = sin6(ph + 6'd16); p = s * $signed({1'b0, a}); cosv = p >>> 5; end
    endfunction
    function signed [11:0] sinv;
        input [5:0] ph; input [7:0] a;
        reg signed [5:0] s; reg signed [15:0] p;
        begin s = sin6(ph); p = s * $signed({1'b0, a}); sinv = p >>> 5; end
    endfunction
    wire signed [11:0] d1x = ex - cosv(lap[7:2], 8'd90),           d1y = ey - sinv(lap[7:2], 8'd60);
    wire signed [11:0] d2x = ex - cosv(lap[7:2] - 6'd5, 8'd82),    d2y = ey - sinv(lap[7:2] - 6'd5, 8'd52);
    wire dot1 = (absv(d1x) + absv(d1y) <= 11'd8) || ((absv(d1x) <= 11'd6) && (absv(d1y) <= 11'd6));
    wire dot2 = (absv(d2x) + absv(d2y) <= 11'd8) || ((absv(d2x) <= 11'd6) && (absv(d2y) <= 11'd6));
    wire dot1o = (absv(d1x) + absv(d1y) <= 11'd10) || ((absv(d1x) <= 11'd7) && (absv(d1y) <= 11'd7));
    wire dot2o = (absv(d2x) + absv(d2y) <= 11'd10) || ((absv(d2x) <= 11'd7) && (absv(d2y) <= 11'd7));
    // arrow under the chosen card
    wire signed [11:0] arx = X - (cx0 + 12'sd130), ary = Y - (cy0 + 12'sd308);
    wire arrow = csel && frame_cnt[4] && (ary >= 12'sd0) && (ary < 12'sd14) && (absv(arx) <= {1'b0, ary[9:0]});

    reg [7:0] bg_mode;
    always @(*) begin
        bg_mode = dot ? C_DOT : C_DOTBG;
        if (card_sh && !card_o) bg_mode = C_BLACK;
        if (card_o) begin
            bg_mode = card_i ? (cdim ? C_PALE : C_WHITE) : (cdim ? C_GREY : C_INK);
            if (e_out) begin
                bg_mode = on_r ? C_TART : C_ASPH;
                if (!on_r && !e_ln1 && ((x[3] ^ y[3]))) bg_mode = C_KERB;     // kerbs on the F1 oval
                if (e_ln1 && !e_ln0) bg_mode = C_WHITE;
                if (e_in) bg_mode = C_GRASS;
                if (e_start) bg_mode = C_WHITE;
                if (dot2o) bg_mode = C_INK;
                if (dot2) bg_mode = on_r ? C_HOT : C_MINT;
                if (dot1o) bg_mode = C_INK;
                if (dot1) bg_mode = on_r ? C_MINT : C_HOT;
            end
            if (card_p) bg_mode = card_pi ? (cdim ? C_GREY : (on_r ? C_MINTD : C_HOT)) : C_INK;
            if (cdim) bg_mode = mix50(bg_mode, C_LPINK);
        end
        if (arrow) bg_mode = C_INK;
    end

    // ---- racer select / VS: diagonal split ----
    wire signed [11:0] diag = X + ((Y - 12'sd240) >>> 2) + ((Y - 12'sd240) >>> 4) - 12'sd320;   // x + 0.31 (y-240)
    wire left_side = diag[11];
    wire [9:0] strp = x + y + {frame_cnt[6:0], 1'b0};
    wire stripe = strp[4];
    wire [9:0] strv = x - {y[8:0], 1'b0} + {frame_cnt[5:0], 3'd0};
    wire streak = (strv[4:0] < 5'd8) && (strv[5] ^ strv[7]);
    wire dim_l = (state == S_CHAR_P1) && char_ok && c1;
    wire dim_r = (state == S_CHAR_P1) && char_ok && !c1;
    wire signed [11:0] fcx = left_side ? 12'sd160 : 12'sd480;
    wire signed [11:0] fdx = X - fcx, fdy = Y - 12'sd176 - (((left_side && !dim_l) || (!left_side && !dim_r)) ? bob : 12'sd0);
    wire [10:0] afx = absv(fdx), afy = absv(fdy);
    wire in_circ = (afx < 11'd80) && (afy < 11'd80) && (afx[6:0] * afx[6:0] + afy[6:0] * afy[6:0] <= 14'd5776);
    wire sel_side = (state == S_CHAR_P2) || (char_ok && (left_side ? !c1 : c1));
    // stat bars
    function [2:0] stat;
        input jc; input [1:0] row;
        case ({jc, row})
            3'b000: stat = 3'd4; 3'b001: stat = 3'd5; 3'b010: stat = 3'd3;
            3'b100: stat = 3'd5; 3'b101: stat = 3'd3; default: stat = 3'd5;
        endcase
    endfunction
    wire [9:0] sbx = x - (left_side ? 10'd150 : 10'd470);
    wire [1:0] srow = (y < 10'd338) ? 2'd0 : (y < 10'd364) ? 2'd1 : 2'd2;
    wire [9:0] sby  = y - 10'd320 - {srow, 4'd0} - {1'b0, srow, 3'd0} - {3'd0, srow, 1'b0};  // y - 320 - 26*row
    wire [2:0] seg  = (sbx < 10'd24) ? 3'd0 : (sbx < 10'd48) ? 3'd1 : (sbx < 10'd72) ? 3'd2 : (sbx < 10'd96) ? 3'd3 : 3'd4;
    wire in_bar = char_scr && (sbx < 10'd120) && (sby < 10'd14) && ((sbx - {4'd0, seg, 4'd0} - {5'd0, seg, 3'd0}) < 10'd20);
    wire [2:0] sval = stat(!left_side, srow);
    wire [5:0] fill_t = (sel_t > 6'd40) ? 6'd40 : sel_t;
    wire bar_on = (seg < sval) && (!sel_side || ({3'd0, seg} * 6'd4 + {4'd0, srow} * 6'd3 < fill_t) || state == S_CHAR_P2);
    // P1 / P2 tag pills above the faces
    wire tagl = pill(X, Y, 12'sd130, 12'sd74, 12'sd190, 12'sd98);
    wire tagr = pill(X, Y, 12'sd450, 12'sd74, 12'sd510, 12'sd98);
    wire hintp = rr_in(X, Y, 12'sd170, 12'sd434, 12'sd470, 12'sd466, 5'd16);

    reg [7:0] bg_char;
    always @(*) begin
        bg_char = left_side ? (stripe ? C_SPLITP : C_HOT) : (stripe ? C_SPLITM : C_MINTD);
        if ((left_side && dim_l) || (!left_side && dim_r)) bg_char = dimc(bg_char);
        if (sel_side && in_circ) bg_char = C_WHITE;
        if (in_bar) bg_char = bar_on ? (((left_side && dim_l) || (!left_side && dim_r)) ? C_GREY : C_WHITE) : C_BLACK;
        if (absv(diag) < 11'd3) bg_char = C_WHITE;
        if ((tagl && ((state == S_CHAR_P2) || (char_ok && !c1))) || (tagr && ((state == S_CHAR_P2) || (char_ok && c1))))
            bg_char = C_INK;
        if (hintp) bg_char = C_INK;
    end

    reg [7:0] bg_vs;
    wire vs_tagl = pill(X, Y, 12'sd120 - slide, 12'sd60, 12'sd180 - slide, 12'sd86);
    wire vs_tagr = pill(X, Y, 12'sd460 + slide, 12'sd60, 12'sd520 + slide, 12'sd86);
    wire vs_pill = rr_in(X, Y, 12'sd180, 12'sd422, 12'sd460, 12'sd462, 5'd18);
    always @(*) begin
        bg_vs = left_side ? (streak ? C_PINK : C_HOT) : (streak ? C_MINT : C_MINTD);
        if (absv(diag) < 11'd5) bg_vs = C_WHITE;
        if (vs_tagl || vs_tagr) bg_vs = C_INK;
        if (vs_pill && vs_t >= 8'd24) bg_vs = C_INK;
    end

    // ---- blend screen: counter, blender, pills ----
    wire signed [11:0] jdy = Y - 12'sd116;                        // jar: y 116..290
    wire [11:0] jhw = 12'd62 - (jdy[11:0] >> 4) - (jdy[11:0] >> 5);   // half width 62 -> 46
    wire signed [11:0] bshk = (state == S_OP_WAIT) ? (bob >>> 1) : 12'sd0;
    wire signed [11:0] jdx = X - 12'sd320 - bshk;
    wire [10:0] ajx = absv(jdx);
    wire in_jar_o = (jdy >= 12'sd0) && (jdy < 12'sd176) && (ajx <= jhw[10:0] + 11'd4);
    wire in_jar   = (jdy >= 12'sd2) && (jdy < 12'sd172) && (ajx <= jhw[10:0]);
    wire signed [11:0] liq_top = 12'sd288 - $signed({4'd0, blend_lvl});
    wire signed [5:0] wv6 = sin6(x[8:3] + frame_cnt[5:0]);
    wire signed [11:0] liq_w = liq_top + $signed({{9{wv6[5]}}, wv6[5:3]});
    wire in_liq = in_jar && (Y >= liq_w);
    wire [9:0] swl = x + y + {frame_cnt[6:0], 1'b0} + ((state == S_OP_WAIT) ? {frame_cnt[5:0], 3'd0} : 10'd0);
    wire shine = in_jar && (jdx >= -12'sd44) && (jdx < -12'sd38) && (jdy > 12'sd16) && (jdy < 12'sd130);
    wire lid_o = rr_in(X, Y, 12'sd250 + bshk, 12'sd100, 12'sd390 + bshk, 12'sd118, 5'd6);
    wire base_o = rr_in(X, Y, 12'sd244 + bshk, 12'sd288, 12'sd396 + bshk, 12'sd354, 5'd14);
    wire base_i = rr_in(X, Y, 12'sd249 + bshk, 12'sd293, 12'sd391 + bshk, 12'sd349, 5'd10);
    wire base_d = rr_in(X, Y, 12'sd290 + bshk, 12'sd300, 12'sd350 + bshk, 12'sd342, 5'd8);
    reg [7:0] fr_col, fr_col2;
    always @(*)
        case (op_reg)
            2'd0: begin fr_col = C_LIME;  fr_col2 = 8'hBD; end
            2'd1: begin fr_col = C_BERRY; fr_col2 = 8'hE5; end
            2'd2: begin fr_col = C_ORNG;  fr_col2 = 8'hF9; end
            default: begin fr_col = C_HOT; fr_col2 = C_PINK; end
        endcase
    // fruit pills and selection rings
    wire [1:0] fi = (x < 10'd116) ? 2'd0 : (x < 10'd240) ? 2'd1 : (x < 10'd518) ? 2'd2 : 2'd3;
    wire signed [11:0] fcx_b = (fi == 2'd0) ? 12'sd68 : (fi == 2'd1) ? 12'sd164 : (fi == 2'd2) ? 12'sd468 : 12'sd568;
    wire fsel = op_sel && (fi == op_reg);
    wire fp_o = rr_in(X, Y, fcx_b - 12'sd46, 12'sd340, fcx_b + 12'sd46, 12'sd388, 5'd12);
    wire fp_i = rr_in(X, Y, fcx_b - 12'sd43 + (fsel ? 12'sd2 : 12'sd0), 12'sd343 + (fsel ? 12'sd2 : 12'sd0),
                            fcx_b + 12'sd43 - (fsel ? 12'sd2 : 12'sd0), 12'sd385 - (fsel ? 12'sd2 : 12'sd0), 5'd10);
    wire signed [11:0] rgx = X - fcx_b, rgy = Y - 12'sd294 + ((fsel) ? (12'sd8 + bob) : 12'sd0);
    wire [10:0] arg = absv(rgx), agy = absv(rgy);
    wire [13:0] rg2 = arg[6:0] * arg[6:0] + agy[6:0] * agy[6:0];
    wire ring_o = fsel && (arg < 11'd48) && (agy < 11'd48) && (rg2 <= 14'd1936);
    wire ring_i = (rg2 <= 14'd1600);
    wire cnt_pill = (state == S_OP_WAIT) && rr_in(X, Y, 12'sd284, 12'sd424, 12'sd356, 12'sd470, 5'd14);

    reg [7:0] bg_op;
    always @(*) begin
        bg_op = dot ? C_DOT : C_DOTBG;
        if (y >= 10'd326) bg_op = (y < 10'd332) ? C_INK : C_COUNT;
        if (ring_o) bg_op = ring_i ? C_WHITE : C_HOT;
        if (in_jar_o) bg_op = C_INK;
        if (in_jar) bg_op = in_liq ? (swl[4] ? fr_col : fr_col2) : C_GLASS;
        if (in_jar && in_liq && (Y < liq_w + 12'sd3)) bg_op = C_WHITE;
        if (shine) bg_op = C_WHITE;
        if (lid_o) bg_op = C_INK;
        if (base_o) bg_op = base_i ? (base_d ? C_INK : C_HOT) : C_INK;
        if (fp_o) bg_op = fp_i ? C_WHITE : (fsel ? C_HOT : C_INK);
        if (cnt_pill) bg_op = C_INK;
    end

    // ---- result card scene ----
    wire signed [11:0] cdx = X - 12'sd320, cdy = Y - 12'sd240;
    wire r_ray = ray16(cdx, cdy);
    wire [10:0] oct = (absv(cdx) > absv(cdy)) ? absv(cdx) + (absv(cdy) >> 1) : absv(cdy) + (absv(cdx) >> 1);
    wire [10:0] ringv = oct - {2'b00, frame_cnt, 1'b0};
    wire card_sh2 = rr_in(X, Y, 12'sd118, card_y + 12'sd8, 12'sd538, card_y + 12'sd308, 5'd24);
    wire card_o2  = rr_in(X, Y, 12'sd110, card_y, 12'sd530, card_y + 12'sd300, 5'd24);
    wire card_i2  = rr_in(X, Y, 12'sd115, card_y + 12'sd5, 12'sd525, card_y + 12'sd295, 5'd20);
    wire card_l2  = rr_in(X, Y, 12'sd121, card_y + 12'sd11, 12'sd519, card_y + 12'sd289, 5'd16) &&
                   !rr_in(X, Y, 12'sd124, card_y + 12'sd14, 12'sd516, card_y + 12'sd286, 5'd14);
    wire signed [11:0] fcy = Y - (card_y + 12'sd90);
    wire [10:0] afcx = absv(cdx), afcy = absv(fcy);
    wire [13:0] fc2 = afcx[6:0] * afcx[6:0] + afcy[6:0] * afcy[6:0];
    wire face_ring = (afcx < 11'd70) && (afcy < 11'd70) && (fc2 <= 14'd4356);
    wire face_bg   = (fc2 <= 14'd3721);
    wire sp_l_o = pill(X, Y, 12'sd150, card_y + 12'sd236, 12'sd300, card_y + 12'sd272);
    wire sp_l_i = rr_in(X, Y, 12'sd153, card_y + 12'sd239, 12'sd297, card_y + 12'sd269, 5'd10);
    wire sp_r_o = pill(X, Y, 12'sd340, card_y + 12'sd236, 12'sd490, card_y + 12'sd272);
    wire sp_r_i = rr_in(X, Y, 12'sd343, card_y + 12'sd239, 12'sd487, card_y + 12'sd269, 5'd10);
    wire lose_p = (rt >= 8'd60) && rr_in(X, Y, 12'sd20, 12'sd372, 12'sd200, 12'sd470, 5'd18);
    wire key_p  = (rt >= 8'd60) && rr_in(X, Y, 12'sd208, 12'sd446, 12'sd364, 12'sd476, 5'd12);
    reg [7:0] bg_card;
    always @(*) begin
        bg_card = r_ray ? C_HOT : C_PINK;
        if (r_ray && ringv[5]) bg_card = C_RAY2;
        if (card_sh2 && !card_o2) bg_card = C_BLACK;
        if (card_o2) bg_card = card_i2 ? (card_l2 ? C_HOT : C_WHITE) : C_INK;
        if (card_o2 && face_ring) bg_card = face_bg ? C_LPINK : C_HOT;
        if (sp_l_o) bg_card = sp_l_i ? C_HOT : C_INK;
        if (sp_r_o) bg_card = sp_r_i ? C_MINTD : C_INK;
        if (lose_p) bg_card = C_INK;
        if (key_p) bg_card = C_INK;
    end

    // ---- choose the background ----
    wire [7:0] bg0 = attract  ? bg_title :
                     mode_scr ? bg_mode  :
                     char_scr ? bg_char  :
                     (op_scr && vs_on) ? bg_vs :
                     op_scr   ? bg_op    :
                     ph_card  ? bg_card  : bg_race;

    // =====================================================================
    // STAGE 0 - overlays (above sprites): juice wipe, confetti, hearts,
    //           dizzy stars, viewfinder; spotlight dim; flash
    // =====================================================================
    // juice wipe
    wire signed [5:0] jw6 = sin6(x[9:4] + frame_cnt[5:0]);
    wire signed [5:0] jw7 = sin6({x[6:2]} - {frame_cnt[4:0], 1'b0});
    wire signed [11:0] jedge = wipe_l + $signed({{8{jw6[5]}}, jw6[5:2]}) + $signed({{9{jw7[5]}}, jw7[5:3]});
    wire wet   = (ph_wipe || (ph_card && rt < 8'd56)) && (Y >= jedge) && !(ph_card && card_o2);
    wire wet_h = wet && (Y < jedge + 12'sd4);
    wire [9:0] bub_y = y + {rt[6:0], 3'b000};
    wire [11:0] bh2 = hash(x[9:4], {2'b00, bub_y[9:4]});
    wire bub = wet && (bh2[2:0] == 3'd0) && ((x[3:0] == 4'd2 || x[3:0] == 4'd7) && bub_y[3:0] >= 4'd3 && bub_y[3:0] <= 4'd7 ||
                                              (bub_y[3:0] == 4'd2 || bub_y[3:0] == 4'd8) && x[3:0] >= 4'd3 && x[3:0] <= 4'd6);

    // spotlight on the winner during the photo finish
    wire [9:0] wtop = winner_p2 ? top2 : top1;
    wire [9:0] wx_  = winner_p2 ? p2_x : p1_x;
    wire signed [11:0] sdx = XR - $signed({2'b00, wx_ + (rw >> 1)});
    wire signed [11:0] sdy = YR - $signed({2'b00, wtop + (rh >> 1)});
    wire [10:0] asx = absv(sdx), asy = absv(sdy);
    wire [10:0] asy2 = asy + (asy >> 2);
    wire [19:0] sd2 = asx[9:0] * asx[9:0] + asy2[9:0] * asy2[9:0];
    wire [7:0]  srad = 8'd118 + {{4{bob6[5]}}, bob6[5:2]};
    wire spot_dim = ph_photo && !((asx < 11'd200) && (asy2 < 11'd200) && (sd2 <= {4'd0, srad} * {4'd0, srad}));
    // viewfinder corners + REC dot
    function vf_corner;
        input [9:0] px, py, cx, cy; input sx, sy;   // sx/sy: 1 = arm goes left / up
        reg [9:0] ax, ay;
        begin
            ax = sx ? cx - px : px - cx;  ay = sy ? cy - py : py - cy;
            vf_corner = ((ax < 10'd34) && (ay < 10'd4)) || ((ax < 10'd4) && (ay < 10'd34));
        end
    endfunction
    wire vf = ph_photo && (vf_corner(x, y, 10'd40, 10'd140, 1'b0, 1'b0) || vf_corner(x, y, 10'd600, 10'd140, 1'b1, 1'b0) ||
                           vf_corner(x, y, 10'd40, 10'd420, 1'b0, 1'b1) || vf_corner(x, y, 10'd600, 10'd420, 1'b1, 1'b1));
    wire rec = ph_photo && frame_cnt[4] && puff(X, Y, 12'sd567, 12'sd157, 4'd7);
    wire dim_race = spot_dim || (ph_wipe && !wet);

    // confetti (from the card onward): one piece per 32x32 cell
    wire [9:0] cfy = y - {frame_cnt, 2'b00};                                     // falls 4 px/frame
    wire [11:0] cf = hash({3'd0, x[9:5]} + 8'd3, {3'd0, cfy[9:5]});
    wire signed [5:0] cfw = sin6({cf[5:0]} + frame_cnt[6:1]);
    wire [4:0] cf_ox = {1'b0, cf[6:3]} + 5'd6 + {{2{cfw[5]}}, cfw[5:3]};
    wire [4:0] cf_oy = {1'b0, cf[10:7]} + 5'd4;
    wire [4:0] cf_dx = x[4:0] - cf_ox, cf_dy = cfy[4:0] - cf_oy;
    wire [1:0] cf_ph = frame_cnt[3:2] + cf[1:0];                 // spinning: width 2 / 5 / 8 / 5
    wire [3:0] cf_w  = (cf_ph == 2'd0) ? 4'd2 : (cf_ph == 2'd2) ? 4'd8 : 4'd5;
    wire confetti = ph_card && (rt >= 8'd58) && !card_o2 && (cf[11:10] != 2'd3) && (cf_dx < {1'b0, cf_w}) && (cf_dy < 5'd10);
    reg [7:0] cf_col;
    always @(*)
        case (cf[2:1])
            2'd0: cf_col = C_HOT; 2'd1: cf_col = C_WHITE; 2'd2: cf_col = C_INK; default: cf_col = C_YEL;
        endcase

    // hearts and drops (celebrate_anim particles), 16x16 masks drawn 2x
    reg [1:0] prt;  reg prt_heart;
    integer q;
    always @(*) begin
        prt = 2'd0; prt_heart = 1'b0;
        for (q = 5; q >= 0; q = q - 1) begin : PR
            reg [10:0] pdx, pdy; reg [15:0] fr, ln;
            fr = 16'd0; ln = 16'd0;
            pdx = {1'b0, x} - {1'b0, part_x[10*q +: 10]};
            pdy = {1'b0, y} - {1'b0, part_y[10*q +: 10]};
            if (ph_card && part_on[q] && !pdx[10] && pdx < 11'd32 && !pdy[10] && pdy < 11'd32) begin
                fr = (q % 2 == 0) ? heart_fill(pdy[4:1]) : drop_fill(pdy[4:1]);
                ln = (q % 2 == 0) ? heart_line(pdy[4:1]) : drop_line(pdy[4:1]);
                if (fr[4'd15 - pdx[4:1]])      begin prt = 2'd1; prt_heart = (q % 2 == 0); end
                else if (ln[4'd15 - pdx[4:1]]) begin prt = 2'd2; prt_heart = (q % 2 == 0); end
            end
        end
    end

    // dizzy stars around the squeezed loser
    wire signed [11:0] st1x = 12'sd72 + cosv(frame_cnt[5:0], 8'd36), st1y = 12'sd394 + sinv(frame_cnt[5:0], 8'd8);
    wire signed [11:0] st2x = 12'sd72 + cosv(frame_cnt[5:0] + 6'd21, 8'd36), st2y = 12'sd394 + sinv(frame_cnt[5:0] + 6'd21, 8'd8);
    wire signed [11:0] st3x = 12'sd72 + cosv(frame_cnt[5:0] + 6'd42, 8'd36), st3y = 12'sd394 + sinv(frame_cnt[5:0] + 6'd42, 8'd8);
    function star;
        input signed [11:0] px, py, cx, cy;
        reg [10:0] ax, ay;
        begin
            ax = absv(px - cx); ay = absv(py - cy);
            star = (ax + ay <= 11'd3) || (ax == 11'd0 && ay <= 11'd6) || (ay == 11'd0 && ax <= 11'd6);
        end
    endfunction
    wire stars = ph_card && (rt >= 8'd64) && (star(X, Y, st1x, st1y) || star(X, Y, st2x, st2y) || star(X, Y, st3x, st3y));

    reg       ov_on; reg [7:0] ov_c;
    always @(*) begin
        ov_on = 1'b1; ov_c = C_WHITE;
        if      (vf || rec)       ov_c = rec ? C_RED : C_WHITE;
        else if (stars)           ov_c = C_YEL;
        else if (prt == 2'd1)     ov_c = prt_heart ? C_HOT : C_PINK;
        else if (prt == 2'd2)     ov_c = C_INK;
        else if (confetti)        ov_c = cf_col;
        else if (bub)             ov_c = C_LPINK;
        else if (wet_h)           ov_c = C_LPINK;
        else if (wet)             ov_c = C_HOT;
        else                      ov_on = 1'b0;
    end

    // =====================================================================
    // ROMs (address registered inside: data valid in stage 1)
    // =====================================================================
    wire [7:0] q0, q1, q2, q3;
    jj_rom_atlas u_atl_a (.clk(clk), .en(pix_en),
        .addr_a(pa0), .addr_b(pa1), .q_a(q0), .q_b(q1));
    jj_rom_atlas u_atl_b (.clk(clk), .en(pix_en),
        .addr_a(pa2), .addr_b(pa3), .q_a(q2), .q_b(q3));
    wire [3:0] hq0, hq1;
    jj_rom_heads u_heads (.clk(clk), .en(pix_en),
        .addr_a(h_addr[8]), .addr_b(h_addr[9]), .q_a(hq0), .q_b(hq1));
    wire [15:0] fq, fq_unused;
    jj_rom_font u_font (.clk(clk), .en(pix_en),
        .addr_a(font_addr), .addr_b(11'd0), .q_a(fq), .q_b(fq_unused));

    // =====================================================================
    // Stage 0 -> 1 registers
    // =====================================================================
    reg        a_thit; reg [7:0] a_tcol; reg [2:0] a_tfc;
    reg [7:0]  a_bg;
    reg [NL-1:0] a_in;
    reg [NL-1:0] a_dim, a_wet;
    reg [1:0]  a_pnt [0:NL-1];
    reg        a_ov;  reg [7:0] a_ovc;
    reg        a_rdim, a_flash, a_flash2;
    integer m;
    always @(posedge clk) if (pix_en) begin
        a_thit <= t_hit; a_tcol <= t_col; a_tfc <= t_fc;
        a_bg   <= bg0;
        a_in   <= l_in & ~{NL{ph_race && wet}};
        for (m = 0; m < NL; m = m + 1) begin
            a_dim[m] <= l_dim[m]; a_wet[m] <= l_wet[m]; a_pnt[m] <= l_pnt[m];
        end
        a_ov <= ov_on; a_ovc <= ov_c;
        a_rdim   <= dim_race;
        a_flash  <= ph_flash && (rt == 8'd0);
        a_flash2 <= ph_flash && (rt == 8'd1);
    end

    // =====================================================================
    // STAGE 1 - sprite colours, priority, overlays, headings
    // =====================================================================
    function [7:0] recol;               // paint / liquid keys
        input [7:0] c; input [1:0] pnt; input wetp;
        begin
            recol = c;
            if (c == 8'h1C)      recol = (pnt == 2'd2) ? C_MINT  : C_HOT;
            else if (c == 8'h10) recol = (pnt == 2'd2) ? C_MINTD : C_HOTD;
            else if (c == 8'h03) recol = !wetp ? C_GLASS : (pnt == 2'd3) ? C_RED : (pnt == 2'd2) ? C_MINT : C_HOT;
        end
    endfunction
    // which layer of each port was hit (the first of the pair wins)
    wire        o0 = a_in[0] ? 1'b0 : 1'b1;
    wire        o1 = a_in[2] ? 1'b0 : 1'b1;
    wire        o2 = a_in[4] ? 1'b0 : 1'b1;
    wire        o3 = a_in[6] ? 1'b0 : 1'b1;
    wire        v0 = (a_in[0] | a_in[1]) && (q0 != TRANSP);
    wire        v1 = (a_in[2] | a_in[3]) && (q1 != TRANSP);
    wire        v2 = (a_in[4] | a_in[5]) && (q2 != TRANSP);
    wire        v3 = (a_in[6] | a_in[7]) && (q3 != TRANSP);
    wire [7:0]  s0c = recol(q0, a_pnt[{2'd0, o0}], a_wet[{2'd0, o0}]);
    wire [7:0]  s1c = recol(q1, a_pnt[{2'd1, o1}], a_wet[{2'd1, o1}]);
    wire [7:0]  s2c = recol(q2, a_pnt[{2'd2, o2}], a_wet[{2'd2, o2}]);
    wire [7:0]  s3c = recol(q3, a_pnt[{2'd3, o3}], a_wet[{2'd3, o3}]);
    wire        d0 = a_dim[{2'd0, o0}], d1 = a_dim[{2'd1, o1}], d2 = a_dim[{2'd2, o2}], d3 = a_dim[{2'd3, o3}];

    reg [7:0] scene;
    always @(*) begin
        if      (v0) scene = d0 ? dimc(s0c) : s0c;
        else if (v1) scene = d1 ? dimc(s1c) : s1c;
        else if (v2) scene = d2 ? dimc(s2c) : s2c;
        else if (v3) scene = d3 ? dimc(s3c) : s3c;
        else         scene = a_bg;
        if (a_rdim) scene = dimc(scene);
    end

    function [7:0] hpal;
        input [3:0] i;
        case (i)
            4'd1: hpal = C_WHITE; 4'd2: hpal = C_LPINK; 4'd3: hpal = C_HOT;
            4'd4: hpal = C_BLACK; 4'd5: hpal = C_HOTD;  default: hpal = C_WHITE;
        endcase
    endfunction

    reg [7:0] below;
    always @(*) begin
        below = a_ov ? a_ovc : scene;
        if (a_in[9] && hq1 != 4'd0) below = hpal(hq1);
        if (a_in[8] && hq0 != 4'd0) below = hpal(hq0);
    end

    wire [1:0] lvl = fq[5'd15 - {a_tfc, 1'b0} -: 2];

    // =====================================================================
    // Stage 1 -> 2 registers, STAGE 2: text blend + flash
    // =====================================================================
    reg [7:0] b_below, b_tc; reg [1:0] b_lvl; reg b_fl, b_fl2;
    always @(posedge clk) if (pix_en) begin
        b_below <= below;
        b_tc    <= a_tcol;
        b_lvl   <= a_thit ? lvl : 2'd0;
        b_fl    <= a_flash;
        b_fl2   <= a_flash2;
    end

    always @(*) begin
        case (b_lvl)
            2'd0: color = b_below;
            2'd1: color = mixw(b_below, b_tc, 1'b0);
            2'd2: color = mixw(b_below, b_tc, 1'b1);
            default: color = b_tc;
        endcase
        if (b_fl)  color = C_WHITE;
        if (b_fl2) color = mix50(color, C_WHITE);
    end
endmodule

// ---------------------------------------------------------------------------
// JJ_TEXT - one line of text at (x0, y0) (x0 may be negative), scale 1/2/4.
// Says whether (X, Y) is on a non-blank character and which character,
// font row and font column.  Strings: last character in byte 0 (Verilog
// literal order), n characters used.
module jj_text #(
    parameter LEN = 50
)(
    input  wire signed [11:0] X, Y,
    input  wire               en,
    input  wire signed [11:0] x0, y0,
    input  wire [1:0]         scale,
    input  wire [6:0]         n,
    input  wire [8*LEN-1:0]   str,
    output wire               hit,
    output wire [7:0]         code,
    output wire [3:0]         frow,
    output wire [2:0]         fcol
);
    wire signed [11:0] dx = X - x0;
    wire signed [11:0] dy = Y - y0;
    wire [10:0] dxs = dx[10:0] >> scale;
    wire [10:0] dys = dy[10:0] >> scale;
    wire [7:0]  idx = dxs[10:3];
    assign frow = dys[3:0];
    assign fcol = dxs[2:0];
    wire in_y = !dy[11] && (dys < 11'd16);
    wire in_x = !dx[11] && (idx < {1'b0, n});
    wire [9:0] base = {n - 7'd1 - idx[6:0], 3'b000};
    assign code = in_x ? str[base +: 8] : 8'h20;
    assign hit  = en && in_x && in_y && (code != 8'h20);
endmodule

// ---------------------------------------------------------------------------
// Dual-port ROMs in block RAM (M9K), loaded with string-literal $readmemh paths
// so both Quartus II 9.1 SP2 (Error 10853 fix) and Quartus II 13.1 compile cleanly.
// Both reads are registered with the pixel enable.
module jj_rom_atlas (
    input  wire        clk,
    input  wire        en,
    input  wire [15:0] addr_a, addr_b,
    output reg  [7:0]  q_a, q_b
);
    reg [7:0] rom [0:65535];
    initial $readmemh("jj_atlas.hex", rom);
    always @(posedge clk) if (en) q_a <= rom[addr_a];
    always @(posedge clk) if (en) q_b <= rom[addr_b];
endmodule

module jj_rom_heads (
    input  wire        clk,
    input  wire        en,
    input  wire [16:0] addr_a, addr_b,
    output reg  [3:0]  q_a, q_b
);
    reg [3:0] rom [0:131071];
    initial $readmemh("jj_heads.hex", rom);
    always @(posedge clk) if (en) q_a <= rom[addr_a];
    always @(posedge clk) if (en) q_b <= rom[addr_b];
endmodule

module jj_rom_font (
    input  wire        clk,
    input  wire        en,
    input  wire [10:0] addr_a, addr_b,
    output reg  [15:0] q_a, q_b
);
    reg [15:0] rom [0:2047];
    initial $readmemh("jj_font.hex", rom);
    always @(posedge clk) if (en) q_a <= rom[addr_a];
    always @(posedge clk) if (en) q_b <= rom[addr_b];
endmodule
