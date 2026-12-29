#!/usr/bin/env python3
"""png2hex.py - convert a PNG sprite to the .hex format used by sprite_rom.

Usage:
    python png2hex.py face_joey.png              -> face_joey.hex
    python png2hex.py art/car.png car.hex        (explicit output name)
    python png2hex.py face_joey.png --preview    also writes face_joey_preview.png
                                                 (what the FPGA will show, 8x zoom)

Output: one byte in hex per line, row-major, top-left pixel first.
Colour: 8-bit RGB332 (RRRGGGBB).  E3 = transparent.
  - pure magenta (255, 0, 255) or a transparent PNG pixel (alpha < 128) -> E3
  - any OTHER colour that happens to round to E3 is nudged to E2, so it stays
    visible
The PNG must have the exact size for its file name:
  face_*  32x32    body_*  32x48    car  64x32    drink / sweet  16x16
(for other names any size is accepted and just reported).

car.png: paint the bodywork pure green (0, 255, 0) = 1C; the FPGA repaints it
red for Player 1 and blue for Player 2.  Wheel hubs in grey (146, 146, 170)
= 92 flicker while the car moves.

Requires Pillow:  pip install pillow
"""
import os, sys
from PIL import Image

SIZES = {"face_": (32, 32), "body_": (32, 48), "car": (64, 32),
         "drink": (16, 16), "sweet": (16, 16)}
TRANSP = 0xE3

def rgb332(r, g, b):
    return (round(r * 7 / 255) << 5) | (round(g * 7 / 255) << 2) | round(b * 3 / 255)

def convert(src, dst, preview=False):
    im = Image.open(src).convert("RGBA")
    w, h = im.size
    base = os.path.basename(src).lower()
    for prefix, size in SIZES.items():
        if base.startswith(prefix) and (w, h) != size:
            sys.exit("ERROR: %s is %dx%d but must be exactly %dx%d" % (src, w, h, size[0], size[1]))
    out, nudged = [], 0
    for y in range(h):
        for x in range(w):
            r, g, b, a = im.getpixel((x, y))
            if a < 128 or (r, g, b) == (255, 0, 255):
                c = TRANSP
            else:
                c = rgb332(r, g, b)
                if c == TRANSP:
                    c = 0xE2
                    nudged += 1
            out.append(c)
    with open(dst, "w") as f:
        f.write("\n".join("%02X" % c for c in out) + "\n")
    print("%s -> %s : %dx%d, %d lines, %d transparent, %d nudged E3->E2"
          % (src, dst, w, h, len(out), out.count(TRANSP), nudged))
    if preview:
        pv = Image.new("RGB", (w, h))
        for i, c in enumerate(out):
            rgb = (255, 0, 255) if c == TRANSP else \
                  ((c >> 5) * 255 // 7, ((c >> 2) & 7) * 255 // 7, (c & 3) * 255 // 3)
            pv.putpixel((i % w, i // w), rgb)
        name = os.path.splitext(dst)[0] + "_preview.png"
        pv.resize((w * 8, h * 8), Image.NEAREST).save(name)
        print("preview:", name)

if __name__ == "__main__":
    args = [a for a in sys.argv[1:] if not a.startswith("--")]
    if not args:
        sys.exit(__doc__)
    src = args[0]
    dst = args[1] if len(args) > 1 else os.path.splitext(os.path.basename(src))[0] + ".hex"
    convert(src, dst, "--preview" in sys.argv)
