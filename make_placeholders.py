#!/usr/bin/env python3
"""make_placeholders.py - generate every sprite .hex file as simple coloured
shapes, so the project compiles and runs before the real art is drawn.

Usage:  python make_placeholders.py [output_folder]     (default: this folder)

Format (same as png2hex.py): one byte in hex per line, row-major, top-left
pixel first.  Colours are RGB332 (RRRGGGBB).  E3 (magenta) = transparent.

  face_joey.hex, face_juice.hex                 32x32  (1024 lines)
  body_joey_0/1.hex, body_juice_0/1.hex         32x48  (1536 lines)  whole runner
  car.hex                                       64x32  (2048 lines)
  drink.hex, sweet.hex                          16x16  ( 256 lines)

car.hex key colours (changed by vga_renderer.v):
  1C (pure green) = paint  -> red for Player 1, blue for Player 2
  92 (light grey) = wheel hub, flickers while the car moves
No file needed beyond the Python standard library.
"""
import os, sys

T = 0xE3                                   # transparent
BLACK, WHITE, DARK, GREY = 0x00, 0xFF, 0x24, 0x92
RED, YELLOW, PAINT = 0xE0, 0xFC, 0x1C

# a different colour scheme per character
CHARS = {
    "joey":  dict(skin=0xF6, hair=0x64, shirt=0x13, shorts=0x02),   # blue kit
    "juice": dict(skin=0xD1, hair=0x00, shirt=0xF0, shorts=0x60),   # orange kit
}

class Img:
    def __init__(s, w, h): s.w, s.h, s.p = w, h, [T] * (w * h)
    def set(s, x, y, c):
        if 0 <= x < s.w and 0 <= y < s.h: s.p[y * s.w + x] = c
    def rect(s, x0, y0, x1, y1, c):          # inclusive corners
        for y in range(y0, y1 + 1):
            for x in range(x0, x1 + 1): s.set(x, y, c)
    def disc(s, cx, cy, r, c, ry=None):
        ry = ry or r
        for y in range(s.h):
            for x in range(s.w):
                if ((x - cx) / r) ** 2 + ((y - cy) / ry) ** 2 <= 1.0: s.set(x, y, c)
    def line(s, x0, y0, x1, y1, c, t=2):      # thick line
        n = max(abs(x1 - x0), abs(y1 - y0), 1)
        for i in range(n + 1):
            x = round(x0 + (x1 - x0) * i / n); y = round(y0 + (y1 - y0) * i / n)
            s.rect(x, y, x + t - 1, y + t - 1, c)
    def save(s, path):
        assert T not in [c for c in s.p if c != T]
        with open(path, "w") as f:
            f.write("\n".join("%02X" % c for c in s.p) + "\n")

def face(k):
    im = Img(32, 32)
    im.disc(15.5, 16.5, 13, k["skin"])
    for y in range(0, 11):                    # hair = top of the head
        for x in range(32):
            if ((x - 15.5) / 14) ** 2 + ((y - 15.5) / 14) ** 2 <= 1.0: im.set(x, y, k["hair"])
    im.rect(10, 14, 12, 16, BLACK); im.rect(19, 14, 21, 16, BLACK)      # eyes
    im.set(10, 14, WHITE); im.set(19, 14, WHITE)
    im.rect(12, 22, 19, 22, 0xA0); im.rect(13, 23, 18, 23, 0xA0)        # smile
    im.rect(4, 28, 27, 31, k["shirt"])                                  # collar
    return im

def body(k, frame):
    im = Img(32, 48)
    im.disc(16, 8, 7, k["skin"])                                        # head
    for y in range(0, 6):
        for x in range(32):
            if (x - 16) ** 2 + (y - 8) ** 2 <= 60: im.set(x, y, k["hair"])
    im.rect(18, 8, 19, 9, BLACK)                                        # eye (faces right)
    im.rect(10, 16, 21, 31, k["shirt"])                                 # torso
    im.rect(10, 28, 21, 33, k["shorts"])
    if frame == 0:                                                      # stride
        im.line(21, 18, 27, 22, k["skin"], 3); im.line(10, 18, 4, 23, k["skin"], 3)   # arms
        im.line(18, 33, 26, 43, k["skin"], 3); im.line(12, 33, 5, 42, k["skin"], 3)   # legs
        im.rect(26, 44, 31, 46, WHITE); im.rect(2, 43, 7, 45, WHITE)                  # shoes
    else:                                                               # legs passing
        im.line(21, 18, 24, 26, k["skin"], 3); im.line(10, 18, 8, 26, k["skin"], 3)
        im.line(16, 33, 18, 43, k["skin"], 3); im.line(13, 33, 10, 39, k["skin"], 3)
        im.line(10, 39, 5, 41, k["skin"], 3)
        im.rect(18, 44, 24, 46, WHITE); im.rect(2, 40, 6, 43, WHITE)
    return im

def car():
    im = Img(64, 32)                                                    # drives to the right
    im.rect(2, 6, 7, 9, DARK); im.rect(4, 10, 6, 17, DARK)              # rear wing
    im.rect(4, 17, 52, 25, PAINT)                                       # main body
    for i in range(11):                                                 # nose taper
        im.rect(52 + i, 19 + i // 3, 52 + i, 25, PAINT)
    im.rect(10, 12, 36, 17, PAINT)                                      # engine cover
    im.rect(8, 14, 10, 17, PAINT)
    im.rect(24, 9, 40, 16, BLACK)                                       # cockpit (face goes here)
    im.rect(14, 20, 40, 21, WHITE)                                      # stripe
    im.rect(55, 26, 63, 28, DARK)                                       # front wing
    for cx in (13, 49):                                                 # wheels
        im.disc(cx, 25, 6.4, BLACK)
        im.disc(cx, 25, 2.2, GREY)                                      # hub = WHEEL_KEY
        im.set(cx - 4, 25, GREY); im.set(cx + 4, 25, GREY)
        im.set(cx, 21, GREY); im.set(cx, 29, GREY)
    return im

def drink():
    im = Img(16, 16)
    im.rect(9, 0, 10, 4, RED)                                           # straw
    im.rect(2, 4, 13, 5, GREY)                                          # lid
    for y in range(6, 15):                                              # cup narrows down
        ins = (y - 6) // 4
        im.rect(3 + ins, y, 12 - ins, y, WHITE)
    im.rect(4, 9, 11, 11, 0xEC)                                         # orange juice band
    return im

def sweet():
    im = Img(16, 16)
    for i in range(4):                                                  # wrapper ends
        im.rect(i, 7 - i if i < 3 else 5, i, 8 + i if i < 3 else 10, YELLOW)
        im.rect(15 - i, 7 - i if i < 3 else 5, 15 - i, 8 + i if i < 3 else 10, YELLOW)
    im.disc(7.5, 7.5, 4.6, 0xE6)                                        # pink candy
    im.line(5, 5, 10, 10, WHITE, 1); im.line(7, 4, 11, 8, WHITE, 1)     # swirl
    return im

def main():
    out = sys.argv[1] if len(sys.argv) > 1 else os.path.dirname(os.path.abspath(__file__))
    os.makedirs(out, exist_ok=True)
    files = {"car.hex": car(), "drink.hex": drink(), "sweet.hex": sweet()}
    for name, k in CHARS.items():
        files["face_%s.hex" % name] = face(k)
        files["body_%s_0.hex" % name] = body(k, 0)
        files["body_%s_1.hex" % name] = body(k, 1)
    for fn, im in sorted(files.items()):
        im.save(os.path.join(out, fn))
        print("%-18s %2dx%-2d  %4d lines" % (fn, im.w, im.h, im.w * im.h))

if __name__ == "__main__":
    main()
