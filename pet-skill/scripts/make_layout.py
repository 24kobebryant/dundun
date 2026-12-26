#!/usr/bin/env python3
"""Draw the layout guide that is attached to every grid prompt: python3 make_layout.py <cols> <rows> <out.png> [--square]"""
import sys
from PIL import Image, ImageDraw
cols, rows, out = int(sys.argv[1]), int(sys.argv[2]), sys.argv[3]
W, H = (1024, 1024) if "--square" in sys.argv else (1536, 1024)
im = Image.new("RGB", (W, H), (236, 238, 240)); d = ImageDraw.Draw(im)
cw, ch = W / cols, H / rows
for r in range(rows):
    for c in range(cols):
        m = 0.07
        d.rectangle([c * cw + cw * m, r * ch + ch * m, (c + 1) * cw - cw * m, (r + 1) * ch - ch * m], outline=(60, 110, 200), width=4)
im.save(out); print(out, im.size)
