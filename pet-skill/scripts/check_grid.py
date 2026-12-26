"""Programmatic checks on one generated pose grid (one image holding N poses of the pet on a transparent background).

    python3 check_grid.py <grid.png> --rows 2 --cols 4 [--base base.png] [--view sit|side] [--json out.json]
    python3 check_grid.py base-front.png --action base-front --edges edges-front.jpg

Every check returns ok / warn / fail with a measured number, so a failed image can be redrawn with a correction
that names the problem. Checks that need eyes (extra paw, double tail, mirrored markings) are in references/checklist.md.
Needs Pillow, numpy, scipy.
"""
from __future__ import annotations
import argparse, json, os, re, sys
import numpy as np
from PIL import Image
from scipy import ndimage

EIGHT = np.ones((3, 3), int)
# Set on 99 accepted images of 3 cats and 4 dogs and on 5 refused ones (references/examples.md has the numbers)
HAZE = 3.0      # percent of the pet's area
RIM = 24.0      # brightness steps of 255
PALE = 0.15     # share of the rim that is far lighter than the fur next to it


def load(path):
    return np.asarray(Image.open(path).convert("RGBA"))


def poses(arr, n, thresh=24):
    """Connected components -> the n largest are the poses; small ones are attached to the nearest pose or dropped."""
    fg = arr[..., 3] > thresh
    lab, k = ndimage.label(fg, structure=EIGHT)
    if k == 0:
        return [], 0, 0
    idx = np.arange(1, k + 1)
    areas = np.asarray(ndimage.sum(fg, lab, idx))
    order = np.argsort(-areas)
    amax = areas[order[0]]
    big = [int(idx[i]) for i in order if areas[i] >= 0.2 * amax]
    specks = int(sum(areas[i] for i in order if areas[i] < 0.002 * amax))
    boxes = ndimage.find_objects(lab)
    out = []
    for L in big:
        sl = boxes[L - 1]
        out.append(dict(label=L, y0=sl[0].start, y1=sl[0].stop, x0=sl[1].start, x1=sl[1].stop, area=float(areas[L - 1])))
    return out, len(big), specks


def check(path, rows, cols, base=None, view="sit", ground=True, tail_low=False):
    arr = load(path)
    h, w = arr.shape[:2]
    a = arr[..., 3]
    n = rows * cols
    res = []

    def add(name, status, value, note=""):
        res.append(dict(check=name, status=status, value=value, note=note))

    # 1 background really transparent
    corners = [a[:12, :12], a[:12, -12:], a[-12:, :12], a[-12:, -12:]]
    cmax = int(max(c.max() for c in corners))
    opaque_share = float((a > 250).mean())
    add("transparent_background", "ok" if cmax < 24 and opaque_share < 0.75 else "fail", dict(corner_alpha=cmax, opaque_share=round(opaque_share, 3)),
        "background is not transparent" if cmax >= 24 else "")
    ps, count, specks = poses(arr, n)
    # 2 pose count
    add("pose_count", "ok" if count == n else "fail", count, "" if count == n else f"expected {n} separate poses (poses that touch, or are joined by haze, count as one)")
    if count != n:
        return res
    # order row by row
    ps.sort(key=lambda p: (p["y0"] + p["y1"]) / 2)
    grid = []
    for r in range(rows):
        grid += sorted(ps[r * cols:(r + 1) * cols], key=lambda p: (p["x0"] + p["x1"]) / 2)
    # 3 clipping at the canvas edge
    clipped = [i for i, p in enumerate(grid) if p["x0"] <= 1 or p["y0"] <= 1 or p["x1"] >= w - 1 or p["y1"] >= h - 1]
    add("not_clipped", "ok" if not clipped else "fail", clipped, "poses cut off at the image edge" if clipped else "")
    # 4 size consistency
    hs = np.array([p["y1"] - p["y0"] for p in grid], float)
    ws = np.array([p["x1"] - p["x0"] for p in grid], float)
    ar = np.array([p["area"] for p in grid])
    if view == "sit":
        spread = float((hs.max() - hs.min()) / np.median(hs))
        add("size_consistent", "ok" if spread < 0.10 else "warn" if spread < 0.18 else "fail", round(spread, 3), "height of the sitting pet differs between frames")
    else:
        spread = float((ar.max() - ar.min()) / np.median(ar))
        add("size_consistent", "ok" if spread < 0.25 else "warn" if spread < 0.4 else "fail", round(spread, 3), "drawn area differs between frames (side view: loose limit)")
    # 5 baseline per row
    worst = 0.0
    for r in range(rows if ground else 0):
        b = np.array([p["y1"] for p in grid[r * cols:(r + 1) * cols]], float)
        worst = max(worst, float(b.max() - b.min()))
    lim = 0.03 * float(np.median(hs))
    add("same_ground_line", "ok" if worst <= lim else "warn" if worst <= 2.5 * lim or tail_low else "fail", round(worst, 1),
        "" if worst <= lim else "look at the paws: a tail that lies on the ground may be lower than they are, that is right" if tail_low else "feet of one row are not on one line")
    # 6 stray specks and halo
    add("stray_specks", "ok" if specks < 0.002 * ar.sum() else "warn", specks)
    # 6b haze: faint colour that is not at the edge of the fur (a cloud in the background, a web between the legs).
    #    build.py wipes what is fainter than 24 of 255; more than that stays as a dirty patch.  A base has to be free of
    #    both: every later image is drawn from it.
    k = max(1.0, max(w, h) / 1300.0); al = a if k == 1.0 else np.asarray(Image.fromarray(a).resize((int(w / k), int(h / k)), Image.BOX))
    full = al >= 235; size = float(np.sqrt(np.median(ar))) / k
    far = ndimage.distance_transform_edt(~full) > 0.08 * size
    part = lambda lo: 100.0 * float(((al > lo) & far).sum()) / max(1, int(full.sum()))
    haze, faint = part(12 if n == 1 else 24), part(12)
    add("no_haze", "fail" if haze >= HAZE else "warn" if faint >= 1.5 else "ok", round(haze, 2),
        "haze away from the fur" if haze >= HAZE else f"a faint haze ({faint:.1f}); the build wipes it, look whether the edges are good" if faint >= 1.5 else "")
    # a softer band than a short coat has: normal on long fur, a glow on a short coat; only eyes can tell which
    ring = ndimage.distance_transform_edt(~full); ring = (ring > 0.01 * size) & (ring <= 0.02 * size)
    soft = float((al[ring] > 12).mean()) if n == 1 and ring.any() else 0.0
    if n == 1:
        add("soft_edge", "ok" if soft < 0.045 else "warn", round(soft, 3), "" if soft < 0.045 else "a wide soft edge: right for long fur, a glow on a short coat. Decide on the --edges sheet")
    # 6c pale rim: the see-through edge is lighter than the fur just inside it (left over from a white background)
    solid = a >= 245
    rim = (a > 40) & (a < 230) & (ndimage.distance_transform_edt(~solid) <= 4)
    if rim.sum() > 200 and solid.sum() > 200:
        lum = arr[..., :3].astype(np.float32) @ np.array([0.299, 0.587, 0.114], np.float32)
        inner = ndimage.binary_erosion(solid, iterations=3) ^ ndimage.binary_erosion(solid, iterations=8)
        if inner.any():
            iy, ix = ndimage.distance_transform_edt(~inner, return_distances=False, return_indices=True)
            d = float(lum[rim].mean() - lum[inner].mean()); lighter = float((rim & (lum - lum[iy, ix] > 60)).sum() / rim.sum())
            bad = d >= RIM or lighter >= PALE
            add("pale_rim", "fail" if bad else "warn" if d >= 0.75 * RIM or lighter >= 0.6 * PALE or d <= -30 else "ok", dict(lighter=round(d, 1), share=round(lighter, 3)),
                "the edge is lighter than the fur next to it (white halo)" if d > 0 and (bad or d >= 0.75 * RIM) else "")
    # 7 build compared with the approved base (sitting views only: same pose, so proportions must match)
    if base is not None and view == "sit":
        ba = load(base)[..., 3] > 24
        ys, xs = np.nonzero(ba)
        base_ratio = (xs.max() - xs.min()) / (ys.max() - ys.min())
        first_ratio = ws[0] / hs[0]
        rel = float(first_ratio / base_ratio - 1.0)
        add("build_matches_base", "ok" if abs(rel) < 0.10 else "warn" if abs(rel) < 0.18 else "fail", round(rel, 3),
            "frame 1 is wider than the base (drawn fatter)" if rel >= 0.10 else "frame 1 is narrower than the base" if rel <= -0.10 else "")
        # colour of frame 1 vs base (mean of solid pixels)
        b_rgb = load(base); bm = b_rgb[..., 3] > 230
        p = grid[0]; sub = arr[p["y0"]:p["y1"], p["x0"]:p["x1"]]; sm = sub[..., 3] > 230
        dc = float(np.abs(sub[..., :3][sm].mean(0) - b_rgb[..., :3][bm].mean(0)).max())
        add("colour_matches_base", "ok" if dc < 22 else "warn" if dc < 40 else "fail", round(dc, 1), "fur colour drifted from the base" if dc >= 22 else "")
    return res


def edge_sheet(path, out, n=4, size=560):
    """The parts of the outline that go wrong first, enlarged on dark and on light, with a map of every see-through
    pixel (white).  Haze and halos cannot be seen on the grey page an image viewer shows."""
    im = Image.open(path).convert("RGBA"); a = np.asarray(im)[..., 3]; ys, xs = np.nonzero(a > 128)
    x0, x1, y0, y1 = xs.min(), xs.max() + 1, ys.min(), ys.max() + 1; s = int(max(x1 - x0, y1 - y0) * 1.06)
    whole = ((x0 + x1 - s) // 2, (y0 + y1 - s) // 2); boxes = [(whole[0], whole[1], s)]
    if s > 1.2 * size:                              # one large pet: the four quarters as well
        boxes += [(whole[0] + i * s // 2, whole[1] + j * s // 2, s // 2) for j in (0, 1) for i in (0, 1)]
    o = Image.new("RGB", (3 * size, len(boxes) * size))
    seen = Image.fromarray(np.where((a > 12) & (a < 235), 255, np.where(a >= 235, 80, 0)).astype(np.uint8))
    for r, (x, y, t) in enumerate(boxes):
        part = im.crop((x, y, x + t, y + t)).resize((size, size), Image.LANCZOS)
        for c, bg in enumerate(((22, 24, 30), (246, 246, 246))):
            q = Image.new("RGBA", (size, size), bg + (255,)); q.alpha_composite(part); o.paste(q.convert("RGB"), (c * size, r * size))
        o.paste(seen.crop((x, y, x + t, y + t)).resize((size, size), Image.BOX), (2 * size, r * size))
    o.save(out, quality=90)


REAL = 390                                               # how tall or long the pet is on the desktop, in pixels of a sharp (2x) screen


def real_size(path, out, n):
    """The image as small as the pet is on the desktop, on light and on dark: what cannot be seen here is a tiny fault."""
    im = Image.open(path).convert("RGBA"); ps, _, _ = poses(np.asarray(im), n)
    if not ps:
        return
    s = min(1.0, REAL / float(np.median([max(p["x1"] - p["x0"], p["y1"] - p["y0"]) for p in ps])))
    im = im.crop((min(p["x0"] for p in ps), min(p["y0"] for p in ps), max(p["x1"] for p in ps), max(p["y1"] for p in ps)))
    im = im.convert("RGBa").resize((max(1, round(im.width * s)), max(1, round(im.height * s))), Image.LANCZOS).convert("RGBA")
    across = im.width <= im.height; w, h = im.width + 40, im.height + 40
    o = Image.new("RGB", (2 * w, h) if across else (w, 2 * h))
    for i, bg in enumerate(((246, 246, 246), (22, 24, 30))):
        q = Image.new("RGBA", (w, h), bg + (255,)); q.alpha_composite(im, (20, 20)); o.paste(q.convert("RGB"), (i * w, 0) if across else (0, i * h))
    o.save(out, quality=92)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("grid"); ap.add_argument("--rows", type=int, default=2); ap.add_argument("--cols", type=int, default=4)
    ap.add_argument("--base"); ap.add_argument("--view", default="sit", choices=["sit", "side"]); ap.add_argument("--json"); ap.add_argument("--no-ground", action="store_true", help="skip the ground-line check (jumps)")
    ap.add_argument("--action", help="take rows, columns, view and ground check from the actions file (or \"walk\", \"base-front\", \"base-side\")")
    ap.add_argument("--edges", metavar="OUT.jpg", help="also write the outline enlarged on dark and light, to look at, and OUT-real.jpg, the image as small as on the desktop (always do this for the two base images)")
    ap.add_argument("--species", default="cat", choices=["cat", "dog"])
    a = ap.parse_args()
    if a.action in ("base-front", "base-side"):
        a.rows = a.cols = 1; a.view = "side"
    elif a.action == "walk" or re.fullmatch(r"walk[A-Z](-left|-right)?", a.action or ""):      # one grid of the walk, by its name
        a.rows, a.cols, a.view = 2, 4, "side"
    elif a.action:
        d = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "references")
        for sp in (a.species, "cat", "dog"):
            act = json.load(open(os.path.join(d, f"actions-{sp}.json"), encoding="utf-8"))["actions"].get(a.action)
            if act:
                break
        else:
            sys.exit("unknown action " + a.action)
        a.rows, a.cols, a.view = act.get("rows", 2), act.get("cols", 4), act["view"]
        a.no_ground = a.no_ground or bool(act.get("no_ground_check"))
    res = check(a.grid, a.rows, a.cols, a.base, a.view, ground=not a.no_ground, tail_low=a.action == "turn8")
    verdict = "fail" if any(r["status"] == "fail" for r in res) else "warn" if any(r["status"] == "warn" for r in res) else "ok"
    out = dict(image=a.grid, verdict=verdict, checks=res)
    if a.edges:
        edge_sheet(a.grid, a.edges)
        real_size(a.grid, os.path.splitext(a.edges)[0] + "-real.jpg", a.rows * a.cols)
    if a.json:
        json.dump(out, open(a.json, "w"), indent=1, ensure_ascii=False)
    print(verdict, " ".join(f"{r['check']}={r['status']}({r['value']})" for r in res if r["status"] != "ok"))
    return 0 if verdict != "fail" else 1


if __name__ == "__main__":
    sys.exit(main())
