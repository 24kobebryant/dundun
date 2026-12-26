#!/usr/bin/env python3
"""Walk, step 1 of the paw marking: find paw candidates in every frame of a registered walk bank and draw the
review sheets a vision model (or a person) checks.

  python3 paw_candidates.py <bank_dir> <out_dir> --letters AB [--facing left|right] [--walklib DIR]

<bank_dir>: NN.png + meta.json from rows.py (8 frames per grid, grids in the order of --letters).
Writes <out_dir>/candidates.json and <out_dir>/sheet_<n>.jpg (4 frames each: lower body at 3x with a pixel ruler,
each candidate drawn as a cross with its coordinates in bank pixels).
The detector works on a pet facing RIGHT; a bank facing left is mirrored for detection and the coordinates are
mirrored back, so everything written is in the bank's own pixels.
"""
import argparse, json, os, sys
import numpy as np
from PIL import Image, ImageDraw, ImageFont

ap = argparse.ArgumentParser()
ap.add_argument("bank"); ap.add_argument("out"); ap.add_argument("--letters", required=True)
ap.add_argument("--facing", default="right", choices=["left", "right"])
ap.add_argument("--walklib", default=os.path.join(os.path.dirname(os.path.abspath(__file__)), "lib", "walk"))
a = ap.parse_args()
sys.path.insert(0, a.walklib)
import paws as pawlib, gait  # noqa: E402

meta = json.load(open(os.path.join(a.bank, "meta.json")))
W, H = meta["canvas"]
names = [f"{L}{i}" for L in a.letters for i in range(8)]
frames = [Image.open(os.path.join(a.bank, f"{i:02d}.png")).convert("RGBA") for i in range(len(names))]
flip = a.facing == "left"
arrs = [np.asarray(f.transpose(Image.FLIP_LEFT_RIGHT) if flip else f) for f in frames]
ax = (W - 1 - meta["anchor_x"]) if flip else meta["anchor_x"]
geom = gait.Geom(anchor_x=ax, ground=meta["ground_y"], size=(W, H))
G = {L: float(np.median([pawlib.bottom_line(arrs[li * 8 + i][..., 3]).max() for i in range(8)])) for li, L in enumerate(a.letters)}
# how far above the ground a paw can be: up to the belly, less for a short-legged animal (the default 75 px fits a
# cat about 500 px long; with short legs it would take the belly line for paws)
def _belly(al, g):
    bot = pawlib.bottom_line(al); xs = np.nonzero(bot >= 0)[0]
    mid = bot[int(xs.min() + 0.35 * (xs.max() - xs.min())):int(xs.min() + 0.65 * (xs.max() - xs.min()))]
    return g - float(np.percentile(mid[mid >= 0], 20))
LEGZ = 0.85 * float(np.median([_belly(arr[..., 3], G[nm[0]]) for nm, arr in zip(names, arrs)]))
out = {}
for i, nm in enumerate(names):
    al = arrs[i][..., 3]; g = G[nm[0]]
    xmin = np.nonzero((al > 128).any(0))[0].min()
    fore, hind = pawlib.find_paws(al, g, geom.split_x, leg_zone=min(75, LEGZ) - (geom.ground - g), tail=None)
    ps = [dict(p, pair=w) for w, q in (("fore", fore), ("hind", hind)) for p in q]      # by position alone: a guess
    for p in ps:
        p["lift"] = 0.0 if p["planted"] else g - p["y"]
    ps = [p for p in ps if not (p["x"] < xmin + 50 and p["lift"] > 15)]          # tail tip: at the rear end and off the ground
    keep = [p for p in ps if not (not p["planted"] and p["lift"] < 14 and
                                  any(q["planted"] and abs(q["x"] - p["x"]) < 48 for q in ps))]  # heel/toe seen twice
    keep.sort(key=lambda p: p["x"])
    cands = [[round((W - 1 - p["x"]) if flip else p["x"], 1), round(p["y"], 1), "p" if p["planted"] else "a"] for p in keep]
    out[nm] = dict(ground=g, candidates=cands, pairs=[p["pair"] for p in keep], four=len(cands) == 4)
os.makedirs(a.out, exist_ok=True)
json.dump(dict(facing=a.facing, canvas=[W, H], frames=out), open(os.path.join(a.out, "candidates.json"), "w"), indent=1)

Z, top = 3, int(H * 0.45)
try:
    BIG = ImageFont.load_default(size=22)
except TypeError:            # Pillow before 10.1
    BIG = ImageFont.load_default()
for s in range(0, len(names), 4):
    sh = Image.new("RGB", (2 * W * Z, 2 * ((H - top) * Z + 40)), (150, 160, 170))
    d = ImageDraw.Draw(sh)
    for j, nm in enumerate(names[s:s + 4]):
        ox, oy = (j % 2) * W * Z, (j // 2) * ((H - top) * Z + 40)
        crop = frames[s + j].crop((0, top, W, H)).resize((W * Z, (H - top) * Z), Image.LANCZOS)
        sh.paste(crop, (ox, oy + 40), crop)
        d.text((ox + 8, oy + 4), f"frame {nm}   ground y={out[nm]['ground']:.0f}   candidates: {len(out[nm]['candidates'])}", fill=(0, 0, 0), font=BIG)
        for x in range(0, W, 20):
            d.line([(ox + x * Z, oy + 28), (ox + x * Z, oy + (40 if x % 100 == 0 else 34))], fill=(0, 0, 0))
            if x % 100 == 0:
                d.text((ox + x * Z + 3, oy + 16), str(x), fill=(0, 0, 0))
        gy = oy + 40 + (out[nm]["ground"] - top) * Z
        d.line([(ox, gy), (ox + W * Z, gy)], fill=(255, 255, 255))
        for k, (x, y, f) in enumerate(out[nm]["candidates"]):
            cx, cy = ox + x * Z, oy + 40 + (y - top) * Z
            col = (255, 40, 40) if f == "p" else (40, 120, 255)
            d.line([(cx - 14, cy), (cx + 14, cy)], fill=col, width=3); d.line([(cx, cy - 14), (cx, cy + 14)], fill=col, width=3)
            d.text((cx + 12, cy - 38 - 26 * (k % 2)), f"{k + 1}: {x:.0f},{y:.0f} {f}", fill=col, font=BIG, stroke_width=3, stroke_fill=(255, 255, 255))
    sh.save(os.path.join(a.out, f"sheet_{s // 4 + 1}.jpg"), quality=90)
print({nm: len(v["candidates"]) for nm, v in out.items()})
