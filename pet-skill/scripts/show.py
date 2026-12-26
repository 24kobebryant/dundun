#!/usr/bin/env python3
"""Put pictures side by side on white, to show or to look at: python3 show.py <out.jpg> <picture> [<picture> ...]

For example the two base images next to the photos (step 3).  Generated images are transparent; many viewers ignore
that and show a coloured rim that is not there."""
import sys
from PIL import Image, ImageOps

if len(sys.argv) < 3:
    sys.exit(__doc__)
H = 640; tiles = []
for p in sys.argv[2:]:
    im = ImageOps.exif_transpose(Image.open(p)).convert("RGBA")
    box = im.getchannel("A").point(lambda v: 255 if v > 16 else 0).getbbox()
    im = im.crop(box); im = im.resize((max(1, round(im.width * H / im.height)), H), Image.LANCZOS)
    b = Image.new("RGBA", im.size, (255, 255, 255, 255)); b.alpha_composite(im); tiles.append(b.convert("RGB"))
S = Image.new("RGB", (sum(t.width + 16 for t in tiles) + 16, H + 32), (255, 255, 255)); x = 16
for t in tiles:
    S.paste(t, (x, 16)); x += t.width + 16
S.save(sys.argv[1], quality=90); print(sys.argv[1], S.size)
