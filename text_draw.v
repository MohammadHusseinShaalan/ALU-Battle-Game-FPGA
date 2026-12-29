// TEXT_DRAW.v - text-drawing helpers for the VGA renderer.
//
//   text_line   : one line of text (a "text slot") at (x0, y0), scale 1x/2x/4x.
//                 For the pixel (x, y) it says whether the pixel is inside the
//                 line and, if so, which character, font row and font column
//                 it falls on.  The renderer merges all slots and does a
//                 single font_rom lookup.
//   bin2bcd_seq : binary -> BCD for the numbers shown on screen (0..9999),
//                 sequential shift-and-add-3, so no big dividers in the
//                 pixel path.  It re-converts continuously (W+1 clocks).
//   num_ascii4  : 4 BCD digits -> 4 ASCII characters, leading zeros blank
//                 ("   7", "  42", "9801").
//
// Strings follow the Verilog literal convention: the LAST character is in
// byte 0.  A slot holds up to LEN characters; n says how many are used, so a
// short literal assigned to a long register (zero-padded on the left by
// Verilog) still starts at x0:  str = "AB", n = 2 -> "A" at x0, "B" next.

// ---------------------------------------------------------------------------
module text_line #(
    parameter LEN = 16                  // characters in the line
)(
    input  wire [9:0]       x, y,       // pixel being drawn
    input  wire             en,         // 0 = slot off
    input  wire [9:0]       x0, y0,     // top-left corner of the first character
    input  wire [1:0]       scale,      // 0 = 8x16, 1 = 16x32, 2 = 32x64 per char
    input  wire [6:0]       n,          // characters actually used (<= LEN)
    input  wire [8*LEN-1:0] str,        // text in the LOW n bytes (a shorter
                                        // literal is right-aligned by Verilog)
    output wire             hit,        // pixel is on a NON-blank character cell
    output wire [7:0]       code,       // ASCII code under the pixel
    output wire [3:0]       frow,       // font row 0..15
    output wire [2:0]       fcol        // font column 0..7
);
    wire [10:0] dx = {1'b0, x} - {1'b0, x0};     // bit 10 = 1 -> x < x0
    wire [10:0] dy = {1'b0, y} - {1'b0, y0};

    wire [9:0] dxs = dx[9:0] >> scale;          // position in 1x font pixels
    wire [9:0] dys = dy[9:0] >> scale;

    wire [6:0] idx = dxs[9:3];                  // character index along the line

    assign frow = dys[3:0];
    assign fcol = dxs[2:0];

    wire in_y = !dy[10] && (dys < 10'd16);
    wire in_x = !dx[10] && (idx < n);

    // character select: the first character is byte n-1, the last is byte 0
    wire [10:0] base = {n - 7'd1 - idx, 3'b000};
    assign code = (in_x) ? str[base +: 8] : 8'h20;

    assign hit = en && in_x && in_y && (code != 8'h20);
endmodule

// ---------------------------------------------------------------------------
module bin2bcd_seq #(
    parameter W = 14,                   // input width
    parameter D = 4                     // BCD digits out
)(
    input  wire          clk,
    input  wire          rst,
    input  wire [W-1:0]  bin,
    output reg  [4*D-1:0] bcd           // {thousands, hundreds, tens, ones}
);
    reg [W-1:0]   sh;                   // binary bits still to shift in
    reg [4*D-1:0] acc;                  // BCD accumulator
    reg [4:0]     cnt;                  // 0..W

    // add 3 to every digit >= 5 (the "double dabble" correction)
    function [4*D-1:0] adj;
        input [4*D-1:0] v;
        integer k;
        begin
            adj = v;
            for (k = 0; k < D; k = k + 1)
                if (v[4*k +: 4] >= 4'd5)
                    adj[4*k +: 4] = v[4*k +: 4] + 4'd3;
        end
    endfunction

    wire [4*D-1:0] acc_adj = adj(acc);

    always @(posedge clk or posedge rst) begin
        if (rst) begin
            sh <= {W{1'b0}}; acc <= {4*D{1'b0}}; cnt <= 5'd0; bcd <= {4*D{1'b0}};
        end else if (cnt == 5'd0) begin         // start a new conversion
            sh  <= bin;
            acc <= {4*D{1'b0}};
            cnt <= W;
        end else begin
            {acc, sh} <= {acc_adj, sh} << 1;
            cnt <= cnt - 5'd1;
            if (cnt == 5'd1)
                bcd <= {acc_adj[4*D-2:0], sh[W-1]};   // final shift result
        end
    end
endmodule

// ---------------------------------------------------------------------------
module num_ascii4 (
    input  wire [15:0] bcd,             // {d3, d2, d1, d0}
    output wire [31:0] str              // 4 characters, leading zeros -> space
);
    wire [3:0] d3 = bcd[15:12], d2 = bcd[11:8], d1 = bcd[7:4], d0 = bcd[3:0];
    wire b3 = (d3 == 4'd0);
    wire b2 = b3 && (d2 == 4'd0);
    wire b1 = b2 && (d1 == 4'd0);
    assign str = { b3 ? 8'h20 : {4'h3, d3},
                   b2 ? 8'h20 : {4'h3, d2},
                   b1 ? 8'h20 : {4'h3, d1},
                   {4'h3, d0} };
endmodule
