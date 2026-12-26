"""Find the four paws in registered side-view walk frames.

A frame is the cat in profile, facing right, standing on the ground line `ground` of a common canvas.
Everything below is read off the lower outline of the silhouette: bottom(x) = lowest opaque row in column x.

    planted paw : a run of columns whose bottom lies on the ground line
    lifted paw  : a lobe of the lower outline that ends above the ground: either a free-standing lobe
                  (outline rises on both sides) or a shelf next to a planted paw (a step up, then a plateau)

Paws left of `split_x` are hind paws, right of it front paws.  Each paw is reported as
    dict(x=centre column, y=bottom row, lift=ground - y, planted=bool, x0, x1)

The detector is a helper, not an oracle: `annotate()` draws what it found so the result can be checked by eye,
and `overrides` (a dict frame-name -> {"fore": [[x, y], ...], "hind": [...]}) replaces it where it is wrong.
"""
import numpy as np
from PIL import Image, ImageDraw


def bottom_line(alpha, thr=128):
    m = alpha > thr
    h = alpha.shape[0]
    has = m.any(axis=0)
    b = h - 1 - np.argmax(m[::-1, :], axis=0)
    return np.where(has, b, -1).astype(np.int32)


def _runs(mask):
    out, s = [], None
    for i, v in enumerate(mask):
        if v and s is None:
            s = i
        if not v and s is not None:
            out.append((s, i - 1))
            s = None
    if s is not None:
        out.append((s, len(mask) - 1))
    return out


def find_paws(alpha, ground, split_x, leg_zone=42, plant_tol=5, prominence=8, tail=None):
    """Returns (fore, hind): lists of paws, each sorted front to back (largest x first).
    tail=(x_max, lift_min): lobes left of x_max and higher than lift_min are the tail tip, not a paw
    (needed when leg_zone is tall enough to catch a hind paw that is lifted high)."""
    from scipy.signal import find_peaks
    b = bottom_line(alpha).astype(np.float32)
    w = len(b)
    lo = ground - leg_zone                       # above this the outline belongs to belly or tail, not to a paw
    c = np.where(b > lo, b, lo)                  # clip: everything above the zone is "floor" for the peak search
    c = np.concatenate([[lo], c, [lo]])
    peaks, info = find_peaks(c, prominence=prominence, plateau_size=1)
    paws = []
    for pk, l, r in zip(peaks, info["left_edges"], info["right_edges"]):
        y = float(c[pk])
        # extent: columns around the peak within 6 px of its level
        x0, x1 = l - 1, r - 1
        while x0 > 0 and b[x0 - 1] >= y - 6 and (l - 1 - x0) < 24:
            x0 -= 1
        while x1 < w - 1 and b[x1 + 1] >= y - 6 and (x1 - (r - 1)) < 24:
            x1 += 1
        planted = y >= ground - plant_tol
        paws.append(dict(x=(x0 + x1) / 2.0, y=y, planted=bool(planted), x0=int(x0), x1=int(x1)))
    # shelves: a lifted paw right beside a planted one leaves no valley in the outline, only a step and a plateau
    for p in [q for q in paws if q["planted"]]:
        for side in (-1, 1):
            edge = p["x0"] if side < 0 else p["x1"]
            i = edge + side
            # walk off the planted paw until the outline has left the ground
            n = 0
            while 0 <= i < w and b[i] >= ground - plant_tol - 2 and n < 10:
                i += side
                n += 1
            best = None
            for start in range(i, i + side * 10, side):
                cols = [start + side * k for k in range(11)]
                if min(cols) < 0 or max(cols) >= w:
                    break
                win = b[cols]
                if win.min() <= lo + 4 or win.max() > ground - 8:
                    continue
                if win.max() - win.min() <= 6:
                    # extend the plateau, then demand a clear end (outline jumps up by >= 10 px or stops)
                    j = cols[-1]
                    while 0 <= j + side < w and abs(b[j + side] - win.mean()) <= 6:
                        j += side
                    beyond = b[j + side:j + side * 16:side] if side > 0 else b[max(0, j - 15):j][::-1]
                    if len(beyond) == 0 or beyond.min() <= win.mean() - 10:
                        best = (min(start, j), max(start, j))
                    break
            if best is None:
                continue
            x0, x1 = best
            if any(q is not p and abs(q["x"] - (x0 + x1) / 2.0) < 14 for q in paws):
                continue
            paws.append(dict(x=(x0 + x1) / 2.0, y=float(b[x0:x1 + 1].max()), planted=False, x0=int(x0), x1=int(x1)))
    for p in paws:
        p["lift"] = 0.0 if p["planted"] else float(ground - p["y"])
    if tail is not None:
        paws = [p for p in paws if not (p["x"] < tail[0] and p["lift"] > tail[1])]
    fore = sorted([p for p in paws if p["x"] >= split_x], key=lambda p: -p["x"])
    hind = sorted([p for p in paws if p["x"] < split_x], key=lambda p: -p["x"])
    return fore, hind


def apply_override(found, ov, ground):
    """ov: list of [x, y], [x, y, "p"] (planted although drawn a few pixels above the ground line) or
    [x, y, "a"] (in the air although it is within a few pixels of the ground: just lifting or about to land)."""
    if ov is None:
        return found
    out = []
    for item in ov:
        x, y = item[0], item[1]
        flag = item[2] if len(item) > 2 else ""
        planted = flag != "a" and (y >= ground - 5 or flag == "p")
        out.append(dict(x=float(x), y=float(y), planted=bool(planted), lift=0.0 if planted else float(ground - y), x0=int(x - 14), x1=int(x + 14)))
    return sorted(out, key=lambda p: -p["x"])


def annotate(rgba, fore, hind, ground, label="", scale=2, extra=None):
    h, w = rgba.shape[:2]
    bg = Image.new("RGBA", (w, h), (236, 239, 243, 255))
    bg.alpha_composite(Image.fromarray(rgba))
    im = bg.convert("RGB").resize((w * scale, h * scale), Image.LANCZOS)
    d = ImageDraw.Draw(im)
    d.line([(0, ground * scale), (w * scale, ground * scale)], fill=(120, 120, 140))
    for paws, col in ((fore, (220, 0, 0)), (hind, (0, 60, 230))):
        for p in paws:
            x, y = p["x"] * scale, p["y"] * scale
            if p["planted"]:
                d.rectangle([p["x0"] * scale, y - 3, p["x1"] * scale, y + 3], outline=col, width=2)
            else:
                d.ellipse([x - 7, y - 7, x + 7, y + 7], outline=col, width=2)
            d.text((x - 12, y + 8), f"{p['x']:.0f},{p['lift']:.0f}", fill=col)
    for (x, y, col) in (extra or []):
        d.line([(x * scale - 6, y * scale), (x * scale + 6, y * scale)], fill=col, width=2)
        d.line([(x * scale, y * scale - 6), (x * scale, y * scale + 6)], fill=col, width=2)
    d.text((6, 4), label, fill=(0, 0, 0))
    return im
