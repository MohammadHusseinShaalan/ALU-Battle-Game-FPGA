// FONT_ROM.v - 8x16 character font for the VGA text (combinational ROM).
// Generated from an original 5x7 design: each glyph pixel becomes a 2x2
// block shifted to make 2-pixel strokes, inside an 8x16 cell (row 0 and
// row 15 are always empty, so lines of text never touch).
//
//   code : ASCII code of the character (A-Z, 0-9, space ! ( ) * + , - . / : < = > ? _ x)
//          lowercase 'x' is the multiplication sign, '*' is a tick mark;
//          anything else is blank
//   row  : 0..15, row of the cell (0 = top)
//   bits : the 8 pixels of that row, bits[7] = leftmost pixel
//
// Written as a case statement (no memory file, no IP core).  Quartus turns
// it into LUT logic; it is used once in the renderer, after the text slots
// have been merged, so only one copy exists.
module font_rom (
    input  wire [7:0] code,
    input  wire [3:0] row,
    output wire [7:0] bits
);
    reg [127:0] glyph;                  // 16 rows x 8 bits, row 0 in [127:120]

    always @(*) begin
        case (code)
            8'h21: glyph = 128'h00181818181818181818180000181800; // !
            8'h28: glyph = 128'h000C0C181830303030303018180C0C00; // (
            8'h29: glyph = 128'h00303018180C0C0C0C0C0C1818303000; // )
            8'h2A: glyph = 128'h00000003060C0C18D8F0706000000000; // * drawn as a tick mark (piano boost)
            8'h2B: glyph = 128'h000000181818187E7E18181818000000; // +
            8'h2C: glyph = 128'h0000000000000000001C1C1818303000; // ,
            8'h2D: glyph = 128'h000000000000007E7E00000000000000; // -
            8'h2E: glyph = 128'h00000000000000000000003838383800; // .
            8'h2F: glyph = 128'h00060606060C0C181830306060606000; // /
            8'h30: glyph = 128'h003C3C66666E6E7E7E767666663C3C00; // 0
            8'h31: glyph = 128'h001818383818181818181818183C3C00; // 1
            8'h32: glyph = 128'h003C3C666606060C0C181830307E7E00; // 2
            8'h33: glyph = 128'h007E7E0C0C18180C0C060666663C3C00; // 3
            8'h34: glyph = 128'h000C0C1C1C3C3C6C6C7E7E0C0C0C0C00; // 4
            8'h35: glyph = 128'h007E7E60607C7C0606060666663C3C00; // 5
            8'h36: glyph = 128'h001C1C303060607C7C666666663C3C00; // 6
            8'h37: glyph = 128'h007E7E06060C0C181830303030303000; // 7
            8'h38: glyph = 128'h003C3C666666663C3C666666663C3C00; // 8
            8'h39: glyph = 128'h003C3C666666663E3E06060C0C383800; // 9
            8'h3A: glyph = 128'h00000038383838000038383838000000; // :
            8'h3C: glyph = 128'h000C0C181830306060303018180C0C00; // <
            8'h3D: glyph = 128'h00000000007E7E00007E7E0000000000; // =
            8'h3E: glyph = 128'h00303018180C0C06060C0C1818303000; // >
            8'h3F: glyph = 128'h003C3C666606060C0C18180000181800; // ?
            8'h41: glyph = 128'h003C3C666666667E7E66666666666600; // A
            8'h42: glyph = 128'h007C7C666666667C7C666666667C7C00; // B
            8'h43: glyph = 128'h003C3C666660606060606066663C3C00; // C
            8'h44: glyph = 128'h0078786C6C6666666666666C6C787800; // D
            8'h45: glyph = 128'h007E7E606060607C7C606060607E7E00; // E
            8'h46: glyph = 128'h007E7E606060607C7C60606060606000; // F
            8'h47: glyph = 128'h003C3C666660607E7E666666663E3E00; // G
            8'h48: glyph = 128'h006666666666667E7E66666666666600; // H
            8'h49: glyph = 128'h003C3C181818181818181818183C3C00; // I
            8'h4A: glyph = 128'h001E1E0C0C0C0C0C0C0C0C6C6C383800; // J
            8'h4B: glyph = 128'h0066666C6C7878707078786C6C666600; // K
            8'h4C: glyph = 128'h006060606060606060606060607E7E00; // L
            8'h4D: glyph = 128'h0066667E7E7E7E7E7E66666666666600; // M
            8'h4E: glyph = 128'h006666666676767E7E6E6E6666666600; // N
            8'h4F: glyph = 128'h003C3C666666666666666666663C3C00; // O
            8'h50: glyph = 128'h007C7C666666667C7C60606060606000; // P
            8'h51: glyph = 128'h003C3C6666666666667E7E6C6C3E3E00; // Q
            8'h52: glyph = 128'h007C7C666666667C7C78786C6C666600; // R
            8'h53: glyph = 128'h003E3E606060603C3C060606067C7C00; // S
            8'h54: glyph = 128'h007E7E18181818181818181818181800; // T
            8'h55: glyph = 128'h006666666666666666666666663C3C00; // U
            8'h56: glyph = 128'h00666666666666666666663C3C181800; // V
            8'h57: glyph = 128'h006666666666667E7E7E7E7E7E3C3C00; // W
            8'h58: glyph = 128'h00666666663C3C18183C3C6666666600; // X
            8'h59: glyph = 128'h00666666663C3C181818181818181800; // Y
            8'h5A: glyph = 128'h007E7E06060C0C1818303060607E7E00; // Z
            8'h5F: glyph = 128'h000000000000000000000000007E7E00; // _
            8'h78: glyph = 128'h000000000066663C3C18183C3C666600; // x
            default: glyph = 128'h0;            // space and unknown codes
        endcase
    end

    assign bits = glyph[127 - {row, 3'b000} -: 8];
endmodule
