#!/usr/bin/env python3
"""make_art.py - generates the Joey & the Juice art ROMs used by vga_renderer.v

    python make_art.py [Poppins-Bold.ttf] [Poppins-Medium.ttf]

Needs Pillow.  Poppins is a free Google font (SIL Open Font License); pass the
.ttf paths if they are not in this folder.  Writes:

  jj_atlas.hex  65536 lines, 1 byte each   256x256 sprite atlas, RGB332
                E3 = transparent, 1C = paint (racer colour), 10 = dark paint,
                03 = cup liquid (the renderer replaces these three)
  jj_heads.hex  131072 lines, 1 hex digit  16 headings of 256x32, 4-bit palette
                (0 transparent, 1 white, 2 light pink, 3 hot pink, 4 ink, 5 dark pink)
  jj_font.hex   2048 lines, 4 hex digits   8x16 font, 2 bits per pixel
                (coverage 0..3), ASCII 32..127, row-major, pixel 0 in bits 15:14
  jj_preview.png  picture of the atlas and headings (for checking)

Atlas map (x, y, w, h) - must match the localparams in vga_renderer.v:
  faces     joey (0,0) juice (32,0) joey sad (64,0) juice sad (96,0)   32x32
  fruits    apple (128,0) berry (160,0) mango (192,0) dragon (224,0)   32x32
  car       (0,32)  64x32           timer cup (64,32) 32x48   mascot cup (96,32) 32x48
  names     JOEY (0,80) 128x32      JUICE (128,80) 128x32
  runners   (32*(4*char+frame), 112) 32x48, char 0 = Joey, 1 = Juice, 4 frames
  badge     (0,160) 256x48
  banner    (0,208) and (0,224) 256x16 each (one 512-px scrolling banner)
"""
import math, os, sys
import numpy as np
from PIL import Image, ImageDraw, ImageFont

HERE = os.path.dirname(os.path.abspath(__file__))
def find_font(name, arg_i):
    if len(sys.argv) > arg_i: return sys.argv[arg_i]
    for p in (os.path.join(HERE, name), '/usr/share/fonts/truetype/google-fonts/' + name):
        if os.path.exists(p): return p
    sys.exit('cannot find ' + name + ' - pass its path on the command line')
FB = find_font('Poppins-Bold.ttf', 1)
FM = find_font('Poppins-Medium.ttf', 2)

# ---------------- colours (exact RGB332 levels) ----------------
def c(r, g, b): return (r, g, b, 255)
INK = c(0, 0, 0); WHITE = c(255, 255, 255)
HOT = c(255, 36, 170); HOT_D = c(182, 0, 85); PINK = c(255, 109, 170); LPINK = c(255, 182, 255)
MINT = c(73, 219, 85); MINT_D = c(0, 146, 85)
PAINT = c(0, 255, 0); PAINT_D = c(0, 146, 0); LIQ = c(0, 0, 255)
SKIN1 = c(255, 219, 170); SKIN2 = c(182, 109, 85); HAIR1 = c(109, 36, 0); HAIR2 = c(36, 0, 0)
GREY = c(146, 146, 170); DGREY = c(73, 73, 85); YEL = c(255, 219, 0); RED = c(219, 0, 0)
GLASS = c(219, 219, 255); ORANGE = c(255, 146, 0); GREEN = c(36, 182, 0); BROWN = c(146, 73, 0)
CREAM = c(255, 255, 170)

def q332(px):
    r, g, b = px[:3]
    v = (round(r / 255 * 7) << 5) | (round(g / 255 * 7) << 2) | round(b / 255 * 3)
    return v

def to_bytes(im, keys=True):
    """RGBA image -> list of RGB332 bytes, alpha < 128 -> E3."""
    a = np.asarray(im.convert('RGBA'))
    out = []
    for row in a:
        for px in row:
            if px[3] < 128: out.append(0xE3); continue
            v = q332(px)
            want = tuple(px[:3])
            if v == 0xE3: v = 0xE2                     # never transparent by accident
            if v in (0x1C, 0x10, 0x03) and want not in ((0, 255, 0), (0, 146, 0), (0, 0, 255)):
                v ^= 0x20                              # never a recolour key by accident
            out.append(v)
    return out

# ---------------- sprites ----------------
def face(skin, hair, band, sad=False):
    im = Image.new('RGBA', (32, 32)); d = ImageDraw.Draw(im)
    d.ellipse([4, 5, 27, 30], fill=skin, outline=INK)
    d.chord([4, 2, 27, 22], 180, 360, fill=hair, outline=INK)
    d.rectangle([5, 10, 26, 13], fill=band)
    if not sad:
        d.arc([8, 14, 14, 20], 180, 360, fill=INK, width=2); d.arc([17, 14, 23, 20], 180, 360, fill=INK, width=2)
        d.chord([10, 18, 21, 27], 0, 180, fill=c(146, 0, 36), outline=INK)
        d.ellipse([6, 20, 9, 23], fill=PINK); d.ellipse([22, 20, 25, 23], fill=PINK)
    else:
        d.line([(8, 16), (13, 18)], fill=INK, width=2); d.line([(23, 16), (18, 18)], fill=INK, width=2)
        d.ellipse([9, 18, 12, 21], fill=INK); d.ellipse([19, 18, 22, 21], fill=INK)
        d.arc([11, 23, 20, 29], 200, 340, fill=INK, width=2)
        d.ellipse([22, 13, 25, 18], fill=c(146, 219, 255))     # sweat drop
    return im

def car():
    im = Image.new('RGBA', (64, 32)); d = ImageDraw.Draw(im)
    for i in range(10):                                          # straw airbox
        d.rectangle([22 - i // 3, 9 - i, 24 - i // 3, 9 - i], fill=WHITE if (i // 2) % 2 else HOT)
    d.rectangle([1, 6, 8, 9], fill=PAINT_D); d.rectangle([4, 9, 6, 16], fill=DGREY)       # rear wing
    d.polygon([(4, 14), (20, 12), (26, 9), (44, 9), (48, 14), (61, 18), (63, 22), (3, 22)], fill=PAINT, outline=INK)
    d.rectangle([27, 9, 41, 12], fill=(0, 0, 0, 0))              # cockpit opening (the driver's face shows through)
    d.line([(8, 20), (61, 20)], fill=PAINT_D)
    d.line([(18, 15), (56, 18)], fill=WHITE)                     # livery stripe
    d.ellipse([12, 13, 20, 20], fill=WHITE, outline=INK); d.ellipse([14, 15, 18, 18], fill=HOT)  # decal
    d.rectangle([52, 22, 63, 24], fill=PAINT_D)                  # front wing
    for cx in (14, 50):
        d.ellipse([cx - 7, 17, cx + 7, 31], fill=c(36, 36, 36), outline=INK)
        d.ellipse([cx - 3, 21, cx + 3, 27], fill=GREY)
    return im

def runner(shirt, band, skin, hair, ph):
    im = Image.new('RGBA', (32, 48)); d = ImageDraw.Draw(im)
    a = [1.0, 0.35, -1.0, -0.35][ph]
    lift = [0, 1, 0, 1][ph]
    y0 = 1 - lift
    d.line([(15, 28 + y0), (15 - 6 * a, 37 + y0), (15 - 4 * a - 1, 46)], fill=c(36, 36, 36), width=3)
    d.line([(15, 28 + y0), (15 + 6 * a, 36 + y0), (15 + 9 * a, 42 + y0)], fill=c(73, 73, 73), width=3)
    d.rectangle([12, 26 + y0, 19, 30 + y0], fill=INK)
    d.line([(16, 15 + y0), (16 - 6 * a, 22 + y0), (16 - 2 * a, 26 + y0)], fill=skin, width=2)
    d.rounded_rectangle([11, 13 + y0, 20, 27 + y0], 2, fill=shirt, outline=INK)
    d.line([(16, 15 + y0), (16 + 6 * a, 21 + y0), (22 + 2 * a, 16 + y0)], fill=skin, width=2)
    cx = int(22 + 2 * a)                                         # juice cup in hand
    d.rectangle([cx - 1, 9 + y0, cx + 3, 16 + y0], fill=WHITE, outline=INK); d.rectangle([cx, 12 + y0, cx + 2, 15 + y0], fill=HOT)
    d.line([(cx + 2, 9 + y0), (cx + 4, 5 + y0)], fill=HOT)
    d.ellipse([10, 1 + y0, 21, 12 + y0], fill=skin, outline=INK)
    d.chord([10, 0 + y0, 21, 9 + y0], 180, 360, fill=hair)
    d.rectangle([10, 4 + y0, 21, 6 + y0], fill=band)
    d.point([(18, 8 + y0)], fill=INK)
    return im

def fruit(kind):
    S = 4; im = Image.new('RGBA', (32 * S, 32 * S)); d = ImageDraw.Draw(im)
    cx, cy, r = 64, 70, 46
    ow = 7
    if kind == 'apple':
        d.ellipse([cx - r, cy - r + 8, cx + r, cy + r], fill=c(109, 219, 36), outline=INK, width=ow)
        d.ellipse([cx - r + 16, cy - r + 20, cx - r + 36, cy - r + 44], fill=c(219, 255, 146))
        d.line([(cx, cy - r + 12), (cx + 8, cy - r - 14)], fill=BROWN, width=10)
        d.ellipse([cx + 8, cy - r - 16, cx + 40, cy - r + 4], fill=GREEN, outline=INK, width=4)
    elif kind == 'berry':
        d.polygon([(cx - r, cy - 16), (cx + r, cy - 16), (cx, cy + r + 8)], fill=c(219, 0, 36), outline=INK)
        d.ellipse([cx - r, cy - r + 4, cx + r, cy + 20], fill=c(219, 0, 36), outline=INK, width=ow)
        d.polygon([(cx - r, cy - 16), (cx + r, cy - 16), (cx, cy + r + 2)], fill=c(219, 0, 36))
        d.line([(cx - r, cy - 10), (cx, cy + r + 8), (cx + r, cy - 10)], fill=INK, width=ow)
        d.polygon([(cx - 30, cy - r + 6), (cx, cy - r + 22), (cx + 30, cy - r + 6), (cx, cy - r - 12)], fill=GREEN, outline=INK)
        for p in [(-20, -8), (12, -14), (22, 8), (-8, 14), (4, 34), (-26, 12), (18, -30), (-14, -28)]:
            d.ellipse([cx + p[0], cy + p[1], cx + p[0] + 7, cy + p[1] + 7], fill=YEL)
    elif kind == 'mango':
        d.ellipse([cx - r, cy - r + 10, cx + r + 6, cy + r], fill=ORANGE, outline=INK, width=ow)
        d.ellipse([cx - r + 12, cy - r + 22, cx - 4, cy], fill=YEL)
        d.ellipse([cx + 6, cy - r - 6, cx + 40, cy - r + 16], fill=GREEN, outline=INK, width=4)
    else:
        d.ellipse([cx - r, cy - r + 6, cx + r, cy + r], fill=HOT, outline=INK, width=ow)
        for k in range(5):
            a = k * 2 * math.pi / 5 - math.pi / 2
            d.polygon([(cx + (r - 12) * math.cos(a - 0.3), cy + 4 + (r - 12) * math.sin(a - 0.3)),
                       (cx + (r + 18) * math.cos(a), cy + 4 + (r + 18) * math.sin(a)),
                       (cx + (r - 12) * math.cos(a + 0.3), cy + 4 + (r - 12) * math.sin(a + 0.3))], fill=MINT, outline=INK)
        d.ellipse([cx - r + 16, cy - r + 22, cx + r - 16, cy + r - 14], fill=WHITE)
        for p in [(-12, -8), (8, 0), (-4, 16), (16, -16), (-18, 10)]:
            d.ellipse([cx + p[0], cy + p[1], cx + p[0] + 5, cy + p[1] + 5], fill=INK)
    small = im.resize((32, 32), Image.LANCZOS)
    a = np.asarray(small).copy(); a[..., 3] = np.where(a[..., 3] > 120, 255, 0)
    return Image.fromarray(a)

def cup(face_on):
    im = Image.new('RGBA', (32, 48)); d = ImageDraw.Draw(im)
    d.polygon([(3, 10), (28, 10), (25, 47), (6, 47)], fill=GLASS, outline=INK)
    for y in range(12, 46):                                      # liquid zone (key colour)
        f = (y - 10) / 37; xl = int(3 + 3 * f) + 2; xr = int(28 - 3 * f) - 2
        d.line([(xl, y), (xr, y)], fill=LIQ)
    d.line([(7, 14), (8, 40)], fill=WHITE)                       # glass shine (drawn over liquid)
    d.rectangle([1, 6, 30, 10], fill=LPINK, outline=INK)
    for i in range(12):
        d.rectangle([19 + i // 3, 6 - i // 2, 21 + i // 3, 6 - i // 2], fill=WHITE if (i // 3) % 2 else HOT)
    if face_on:
        d.ellipse([9, 26, 12, 29], fill=INK); d.ellipse([19, 26, 22, 29], fill=INK)
        d.arc([11, 29, 20, 37], 10, 170, fill=INK, width=2)
        d.ellipse([6, 31, 9, 33], fill=PINK); d.ellipse([22, 31, 25, 33], fill=PINK)
    return im

def bubble_rgba(s, h_max, w_max, fill=WHITE, line=INK, shade=HOT, low=LPINK, stroke=3):
    for size in range(40, 8, -1):
        f = ImageFont.truetype(FB, size)
        tmp = ImageDraw.Draw(Image.new('L', (1, 1)))
        l, t, r, b = tmp.textbbox((0, 0), s, font=f, stroke_width=stroke)
        w, h = r - l + 3, b - t + 3
        if w <= w_max and h <= h_max: break
    im = Image.new('RGBA', (w_max, h_max)); d = ImageDraw.Draw(im)
    ox = (w_max - w) // 2 - l; oy = (h_max - h) // 2 - t
    d.text((ox + 3, oy + 3), s, font=f, fill=shade, stroke_width=stroke, stroke_fill=shade)
    d.text((ox, oy), s, font=f, fill=fill, stroke_width=stroke, stroke_fill=line)
    a = np.asarray(im).copy()
    isfill = np.all(a[..., :3] == fill[:3], axis=-1) & (a[..., 3] > 0)
    rows = (np.arange(h_max)[:, None] > (oy + t + (b - t) * 0.62)) & np.ones((1, w_max), bool)
    a[isfill & rows, :3] = low[:3]
    a[..., 3] = np.where(a[..., 3] > 110, 255, 0)
    # snap every pixel to the nearest of the allowed colours (keeps edges clean)
    pal = np.array([fill[:3], low[:3], line[:3], shade[:3]])
    rgb = a[..., :3].astype(int)
    idx = np.argmin(((rgb[:, :, None, :] - pal[None, None]) ** 2).sum(-1), axis=-1)
    a[..., :3] = pal[idx]
    return Image.fromarray(a)

def badge():
    w, h = 256, 48
    im = Image.new('RGBA', (w, h)); d = ImageDraw.Draw(im)
    d.rounded_rectangle([0, 0, w - 1, h - 1], 24, fill=INK)
    d.rounded_rectangle([3, 3, w - 4, h - 4], 21, outline=HOT, width=2)
    d.polygon([(14, 12), (34, 12), (31, 40), (17, 40)], fill=WHITE)
    d.polygon([(16, 21), (32, 21), (30, 38), (18, 38)], fill=HOT)
    d.rectangle([12, 9, 36, 12], fill=LPINK)
    d.line([(26, 9), (31, 2)], fill=WHITE, width=2)
    d.ellipse([20, 26, 23, 29], fill=WHITE); d.ellipse([26, 26, 29, 29], fill=WHITE)
    f1 = ImageFont.truetype(FB, 17); f2 = ImageFont.truetype(FM, 9)
    d.text((46, 6), "JOEY", font=f1, fill=WHITE)
    d.text((95, 6), "&", font=f1, fill=HOT)
    d.text((113, 6), "THE JUICE", font=f1, fill=WHITE)
    d.text((48, 30), "FRESH LOGIC  -  COE 425", font=f2, fill=LPINK)
    a = np.asarray(im).copy(); a[..., 3] = np.where(a[..., 3] > 110, 255, 0)
    return Image.fromarray(a)

def banner():
    im = Image.new('RGBA', (512, 16), INK); d = ImageDraw.Draw(im)
    f = ImageFont.truetype(FB, 11)
    d.rectangle([4, 2, 251, 13], fill=HOT)
    d.text((128 - d.textlength("JOEY & THE JUICE", font=f) / 2, 0), "JOEY & THE JUICE", font=f, fill=WHITE)
    d.rectangle([256, 0, 511, 15], fill=INK)
    d.text((384 - d.textlength("SQUEEZE THE ALU", font=f) / 2, 0), "SQUEEZE THE ALU", font=f, fill=PINK)
    for hx in (270, 486):                                        # tiny hearts
        d.ellipse([hx, 4, hx + 4, 8], fill=HOT); d.ellipse([hx + 4, 4, hx + 8, 8], fill=HOT)
        d.polygon([(hx, 7), (hx + 8, 7), (hx + 4, 12)], fill=HOT)
    a = np.asarray(im).copy(); a[..., 3] = 255
    return Image.fromarray(a)

# ---------------- build the atlas ----------------
atlas = Image.new('RGBA', (256, 256), (0, 0, 0, 0))
def put(img, x, y): atlas.paste(img, (x, y))
put(face(SKIN1, HAIR1, HOT), 0, 0); put(face(SKIN2, HAIR2, MINT), 32, 0)
put(face(SKIN1, HAIR1, HOT, True), 64, 0); put(face(SKIN2, HAIR2, MINT, True), 96, 0)
for i, k in enumerate(('apple', 'berry', 'mango', 'dragon')): put(fruit(k), 128 + 32 * i, 0)
put(car(), 0, 32); put(cup(False), 64, 32); put(cup(True), 96, 32)
put(bubble_rgba("JOEY", 32, 128, shade=HOT), 0, 80)
put(bubble_rgba("JUICE", 32, 128, shade=MINT_D), 128, 80)
for ch, (sh, bd, sk, hr) in enumerate(((HOT, MINT, SKIN1, HAIR1), (MINT, HOT, SKIN2, HAIR2))):
    for fr in range(4): put(runner(sh, bd, sk, hr, fr), 32 * (4 * ch + fr), 112)
put(badge(), 0, 160)
bn = banner(); put(bn.crop((0, 0, 256, 16)), 0, 208); put(bn.crop((256, 0, 512, 16)), 0, 224)
atlas_bytes = to_bytes(atlas)
with open(os.path.join(HERE, 'jj_atlas.hex'), 'w') as f:
    f.write('\n'.join('%02X' % v for v in atlas_bytes) + '\n')

# ---------------- headings (4-bit palette) ----------------
HEADS = ["ALU BATTLE", "PICK YOUR TRACK", "CHOOSE YOUR RACER", "PICK YOUR BLEND", "JOEY WINS!",
         "JUICE WINS!", "PHOTO FINISH", "TIME UP!", "GO!", "VS", "CHAMPION!", "GET READY", "", "", "", ""]
HPAL = [None, WHITE, LPINK, HOT, INK, HOT_D]
heads = np.zeros((16 * 32, 256), np.uint8)
for i, s in enumerate(HEADS):
    if not s: continue
    if s == "VS": im = bubble_rgba(s, 32, 64, fill=WHITE, line=INK, shade=HOT)
    else:         im = bubble_rgba(s, 32, 256, fill=WHITE, line=HOT, shade=INK)
    a = np.asarray(im)
    for y in range(32):
        for x in range(im.width):
            if a[y, x, 3] == 0: continue
            px = tuple(a[y, x, :3])
            best = min(range(1, 6), key=lambda k: sum((int(px[j]) - HPAL[k][j]) ** 2 for j in range(3)))
            heads[i * 32 + y, x] = best
with open(os.path.join(HERE, 'jj_heads.hex'), 'w') as f:
    f.write('\n'.join('%X' % v for v in heads.flatten()) + '\n')

# ---------------- 8x16 font, 2-bit coverage ----------------
fnt = ImageFont.truetype(FB, 12)
font = np.zeros((128, 16), np.uint32)
def glyph_from_img(im):
    a = np.round(np.asarray(im).astype(float) / 255 * 3).astype(int)
    return [sum(int(a[r, x]) << (14 - 2 * x) for x in range(8)) for r in range(16)]
for code in range(32, 128):
    im = Image.new('L', (8, 16)); d = ImageDraw.Draw(im)
    ch = chr(code)
    if code in (0x7F, 0x5C, 0x60):                               # x, division sign, tick: drawn 8x bigger, then shrunk
        S = 8; big = Image.new('L', (8 * S, 16 * S)); bd = ImageDraw.Draw(big)
        if code == 0x7F:
            bd.line([(1.2 * S, 5.2 * S), (6.8 * S, 10.8 * S)], fill=255, width=int(1.7 * S))
            bd.line([(6.8 * S, 5.2 * S), (1.2 * S, 10.8 * S)], fill=255, width=int(1.7 * S))
        elif code == 0x5C:
            bd.rectangle([0.8 * S, 7.2 * S, 7.2 * S, 8.8 * S], fill=255)
            bd.ellipse([3.0 * S, 3.6 * S, 5.0 * S, 5.6 * S], fill=255); bd.ellipse([3.0 * S, 10.4 * S, 5.0 * S, 12.4 * S], fill=255)
        else:
            bd.line([(0.6 * S, 8.6 * S), (2.8 * S, 11.4 * S), (7.4 * S, 4.4 * S)], fill=255, width=int(1.6 * S), joint='curve')
        im = big.resize((8, 16), Image.LANCZOS)
    else:
        w = d.textlength(ch, font=fnt)
        d.text(((8 - w) / 2, 0), ch, font=fnt, fill=255)
    font[code] = glyph_from_img(im)
with open(os.path.join(HERE, 'jj_font.hex'), 'w') as f:
    rows = []
    for code in range(32, 160):                                  # 128 glyph slots x 16 rows = 2048
        for r in range(16): rows.append('%04X' % (font[code][r] if code < 128 else 0))
    f.write('\n'.join(rows) + '\n')

# ---------------- preview ----------------
prev = Image.new('RGB', (256 * 3 + 16, 512), (40, 40, 40))
av = np.array(atlas_bytes, np.uint8).reshape(256, 256)
def rgb332(v): return (((v >> 5) & 7) * 255 // 7, ((v >> 2) & 7) * 255 // 7, (v & 3) * 85)
lut = np.array([rgb332(v) if v != 0xE3 else (60, 60, 60) for v in range(256)], np.uint8)
prev.paste(Image.fromarray(lut[av]).resize((512, 512), Image.NEAREST), (0, 0))
hp = np.array([(60, 60, 60)] + [h[:3] for h in HPAL[1:]] + [(60, 60, 60)] * 10, np.uint8)
prev.paste(Image.fromarray(hp[heads]), (528, 0))
prev.save(os.path.join(HERE, 'jj_preview.png'))
print('wrote jj_atlas.hex, jj_heads.hex, jj_font.hex, jj_preview.png')
