"""Turn a generated action strip into registered, colour-matched frames.

Usage:
    python3 rows.py <state> <strip.png> <out_dir> <reference_cutout.png> [key=value ...]

Writes <out_dir>/<state>/NN.png (all frames on one shared canvas) and meta.json.
"""
from __future__ import annotations

import json
import os
import sys

import numpy as np
from PIL import Image
from scipy import ndimage, signal

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from core import clean_alpha, load_rgba, premult_resize  # noqa: E402

# frame count, per-frame milliseconds, and how to register frames.
# Timings follow the official Codex pet contract except where noted.
WALK_DUR = [80, 160, 160, 80] * 2  # 4 drawn poses played twice; the two near-identical contact poses are kept short
ROWS = {
    "idle": dict(n=6, dur=[280, 110, 110, 140, 140, 320], xreg="overlap", yreg="bottom"),
    "running-right": dict(n=8, dur=WALK_DUR, xreg="centroid", yreg="bottom"),
    "running-left": dict(n=8, dur=WALK_DUR, xreg="centroid", yreg="bottom"),
    "waving": dict(n=4, dur=[140] * 3 + [280], xreg="overlap", yreg="bottom"),
    "jumping": dict(n=5, dur=[140] * 4 + [280], xreg="centroid", yreg="keep"),
    # drawn as 4 poses (sit -> lie flat); the last pose is held for 4 more frames with a slight breath
    "failed": dict(n=4, pad_to=8, dur=[140] * 7 + [240], xreg="rear", yreg="bottom"),
    "waiting": dict(n=6, dur=[150] * 5 + [260], xreg="overlap", yreg="bottom"),
    # "working": drawn as 4 poses (both paws down, left paw up, both down, right paw up), kneading pace
    "running": dict(n=4, dur=[200, 160, 200, 160], xreg="overlap", yreg="bottom"),
    # slower than the contract (150 ms): the head only has a few drawn positions, so each is held like a real glance
    "review": dict(n=6, dur=[480, 440, 400, 400, 440, 600], xreg="overlap", yreg="bottom"),
}
# Round 3: every action is drawn as ONE image holding 8 consecutive key poses in a grid ("rows x cols", read row by
# row). These are played through smooth.py (in-between frames), so "dur" here is only the plain fallback timing.
ROWS.update({
    "walk8": dict(n=8, grid="4x2", dur=[120] * 8, xreg="top", yreg="bottom", lock=1),
    "lick8": dict(n=8, grid="2x4", dur=[160] * 8, xreg="overlap", yreg="bottom", static=2),
    "wave8": dict(n=8, grid="2x4", dur=[160] * 8, xreg="overlap", yreg="bottom", static=2),
    "work8": dict(n=8, grid="2x4", dur=[160] * 8, xreg="overlap", yreg="bottom", static=2),
    "wait8": dict(n=8, grid="2x4", dur=[200] * 8, xreg="overlap", yreg="bottom", static=2),
    "pant8": dict(n=8, grid="2x4", dur=[200] * 8, xreg="overlap", yreg="bottom", static=2),
    "waveA8": dict(n=8, grid="2x4", dur=[160] * 8, xreg="overlap", yreg="bottom", static=2),
    "lickA8": dict(n=8, grid="2x4", dur=[160] * 8, xreg="overlap", yreg="bottom", static=2),
    "review8": dict(n=8, grid="2x4", dur=[160] * 8, xreg="overlap", yreg="bottom", static=2),
    "idle8": dict(n=8, grid="2x4", dur=[200] * 8, xreg="overlap", yreg="bottom", static=2),
    # side view, hind paws planted: pin the rear edge of the body
    "stretch8": dict(n=8, grid="4x2", dur=[220] * 8, xreg="hind", yreg="bottom"),
    "fail8": dict(n=8, grid="4x2", dur=[200] * 8, xreg="rear", yreg="bottom"),
    "lie8": dict(n=8, grid="4x2", dur=[200] * 8, xreg="rear", yreg="bottom"),
    "roll8": dict(n=8, grid="4x2", dur=[200] * 8, xreg="centroid", yreg="bottom"),
    "jump8": dict(n=8, grid="2x4", dur=[120] * 8, xreg="centroid", yreg="keep"),
    # Round 4: 16 keys = the original 8-pose sheet plus a "slow-motion bridge" sheet for the part RIFE cannot
    # in-between (a paw leaving the ground), or two bridge sheets replacing the original (stretch, roll).
    "wave16": dict(n=16, grid="2x4", dur=[160] * 16, xreg="overlap", yreg="bottom", static=2),
    "lick16": dict(n=16, grid="2x4", dur=[160] * 16, xreg="overlap", yreg="bottom", static=2),
    "stretch16": dict(n=16, grid="4x2", dur=[220] * 16, xreg="hind", yreg="bottom", scales="1,1"),
    "roll16": dict(n=16, grid="4x2", dur=[200] * 16, xreg="centroid", yreg="bottom", scales="1,1"),
    # round-2 strip of 6 head positions (looking down and around), now played with in-betweens
    "review6": dict(n=6, dur=[480, 440, 400, 400, 440, 600], xreg="overlap", yreg="bottom", static=2),
    # getting up from sitting and turning to stand sideways (faces left): the link between sitting and side-view actions
    # sitting -> standing side view in 8 poses: the link between sitting and side actions, and the size reference for side actions
    "turn8": dict(n=8, grid="2x4", dur=[160] * 8, xreg="centroid", yreg="bottom"),
    "stand6": dict(n=6, grid="2x3", dur=[160] * 6, xreg="centroid", yreg="bottom"),
})
ROW_ORDER = ["idle", "running-right", "running-left", "waving", "jumping", "failed", "waiting", "running", "review"]

EIGHT = np.ones((3, 3), dtype=int)


def extract_poses(strip: Image.Image, n: int, thresh: int = 16, grid=None):
    """Cut a strip into n poses by connected components (same idea as the official tool).

    grid=(rows, cols) reads a sheet row by row instead of a single left-to-right strip.
    Returns (poses, mode); each pose is dict(img, x0, y0) in strip coordinates.
    """
    arr = np.asarray(strip.convert("RGBA"))
    fg = arr[..., 3] > thresh
    lab, k = ndimage.label(fg, structure=EIGHT)
    if k == 0:
        raise ValueError("strip is fully transparent")
    idx = np.arange(1, k + 1)
    areas = np.asarray(ndimage.sum(fg, lab, idx))
    cms = ndimage.center_of_mass(fg, lab, idx)
    order = np.argsort(-areas)
    amax = areas[order[0]]
    big = [int(idx[i]) for i in order[:n] if areas[i] >= max(120, 0.2 * amax)]
    mode = "components"
    if len(big) < n:
        if grid:
            raise ValueError(f"found only {len(big)} separate poses, expected {n}")
        return _slot_poses(arr, fg, n), "slots"
    if grid:
        rows_, cols_ = grid
        by_y = sorted(big, key=lambda L: cms[L - 1][0])
        main = []
        for r in range(rows_):
            main += sorted(by_y[r * cols_:(r + 1) * cols_], key=lambda L: cms[L - 1][1])
        mode = f"grid{rows_}x{cols_}"
    else:
        main = sorted(big, key=lambda L: cms[L - 1][1])
    main_c = np.array([cms[L - 1] for L in main])
    member = {L: j for j, L in enumerate(main)}
    dropped = 0
    for i in order:
        L = int(idx[i])
        if L in member:
            continue
        if areas[i] < max(12, 0.002 * amax):
            dropped += int(areas[i])
            continue
        d = main_c - np.array(cms[L - 1])
        member[L] = int(np.argmin(np.abs(d[:, 1]) if not grid else np.hypot(d[:, 0], d[:, 1])))
    lut = np.full(k + 1, -1, dtype=int)
    for L, j in member.items():
        lut[L] = j
    owner = lut[lab]
    poses = []
    for j in range(n):
        m = owner == j
        ys, xs = np.nonzero(m)
        x0, x1, y0, y1 = xs.min(), xs.max() + 1, ys.min(), ys.max() + 1
        sub = arr[y0:y1, x0:x1].copy()
        sub[~m[y0:y1, x0:x1]] = 0
        poses.append(dict(img=Image.fromarray(sub, "RGBA"), x0=int(x0), y0=int(y0)))
    return poses, mode


def _slot_poses(arr, fg, n):
    """Fallback: cut near the equal-slot boundaries, at the emptiest column."""
    h, w = fg.shape
    col = fg.sum(axis=0)
    cuts = [0]
    for i in range(1, n):
        c = round(i * w / n)
        r = int(w / n * 0.2)
        lo, hi = max(0, c - r), min(w, c + r)
        cuts.append(lo + int(np.argmin(col[lo:hi])))
    cuts.append(w)
    poses = []
    for i in range(n):
        m = np.zeros_like(fg)
        m[:, cuts[i]:cuts[i + 1]] = fg[:, cuts[i]:cuts[i + 1]]
        lab, k = ndimage.label(m, structure=EIGHT)
        if k > 1:  # keep the biggest blob and anything reasonably sized
            areas = np.asarray(ndimage.sum(m, lab, np.arange(1, k + 1)))
            keep = np.nonzero(areas >= max(12, 0.002 * areas.max()))[0] + 1
            m = np.isin(lab, keep)
        ys, xs = np.nonzero(m)
        x0, x1, y0, y1 = xs.min(), xs.max() + 1, ys.min(), ys.max() + 1
        sub = arr[y0:y1, x0:x1].copy()
        sub[~m[y0:y1, x0:x1]] = 0
        poses.append(dict(img=Image.fromarray(sub, "RGBA"), x0=int(x0), y0=int(y0)))
    return poses


def solid_mask(im: Image.Image, thresh: int = 128) -> np.ndarray:
    return np.asarray(im.getchannel("A")) > thresh


def even_paws(poses, offs, head: str):
    """A tail that lies on the ground hangs a few pixels below the paws.  With every pose put on its lowest pixel the whole pet drops by that much in the
    one frame in which the tail lifts off.  Here the front paws go down evenly from the first pose to the last.  head: the side the head points to."""
    drop = []
    for p in poses:
        m = solid_mask(p["img"]); c = int(np.nonzero(m)[1].mean()); part = m[:, :c] if head == "left" else m[:, c:]
        drop.append(m.shape[0] - 1 - int(np.nonzero(part.any(axis=1))[0].max()))
    if max(drop) > 0.08 * max(p["img"].height for p in poses):   # not a tail: a lifted paw, or something the columns do not catch
        return offs
    n = len(drop) - 1
    return [(ox, oy + d - (drop[0] + (drop[-1] - drop[0]) * i / n)) for i, ((ox, oy), d) in enumerate(zip(offs, drop))]


def register(poses, n_slots_w: float, xreg: str, yreg: str, lift: float = 1.0):
    """Work out where each pose goes on a shared canvas. Returns per-pose (ox, oy).

    lift (with yreg="keep"): multiply every pose's height above the ground, to make a drawn jump higher."""
    masks = [solid_mask(p["img"]) for p in poses]
    bottoms = [p["y0"] + m.shape[0] for p, m in zip(poses, masks)]
    # a column belongs to the body (not the tail) once it is taller than this
    rear_thr = 0.42 * min(int(m.sum(axis=0).max()) for m in masks)
    # yreg="keep": heights above the ground are kept as drawn. Every strip (or grid row) has its own ground
    # line: the lowest paw found in it, so each row needs at least one pose that stands on the ground.
    line = lambda p: (p.get("strip", 0), p.get("grow", 0))
    grounds = {}
    for p, b in zip(poses, bottoms):
        grounds[line(p)] = max(grounds.get(line(p), 0), b)
    offs = []
    ref = masks[0]
    for i, (p, m) in enumerate(zip(poses, masks)):
        h, w = m.shape
        # vertical: bottom on the ground line, or keep the position drawn in the strip
        oy = -h if yreg == "bottom" else -h + lift * (p["y0"] + h - grounds[line(p)])
        if xreg == "slot":
            slot_c = (p.get("slot", i) + 0.5) * n_slots_w
            ox = p["x0"] - slot_c
        elif xreg == "centroid":
            ox = -np.nonzero(m)[1].mean()
        elif xreg == "bbox":
            ox = -w / 2
        elif xreg == "rear":
            # side view lying down: the hindquarters stay where they are while the front slides
            # forward, so pin the rear edge of the body (the thin tail behind it is ignored)
            ox = -float(_rear_edge(m, rear_thr))
        elif xreg == "hind":
            # side view with the hind paws planted (stretching): pin the spot where the hind paws touch the ground
            re = _rear_edge(m, rear_thr)
            cols = np.nonzero(m[-8:].any(axis=0))[0]
            sel = cols[(cols >= re - 6) & (cols <= re + 0.35 * (w - re))]
            ox = -float((sel.min() + sel.max()) / 2) if len(sel) else -float(re)
        elif xreg == "overlap":
            if i == 0:
                ox = -w / 2
                ref_ox, ref_oy = ox, oy
            else:
                dx, dy = _best_overlap(ref, m)
                # ref pixel (x, y) sits at canvas (x + ref_ox, y + ref_oy); cur pixel = ref pixel - (dx, dy)
                ox, oy_ov = ref_ox + dx, ref_oy + dy
                if yreg == "bottom":
                    oy = oy_ov if abs(oy_ov - oy) <= 12 else oy
        elif xreg == "top":
            # walking: the torso is the rigid part, so lock back + head onto the first frame in x AND y.
            # process() later slides every frame back down so the paws stand on the ground again.
            if i == 0:
                ox = -np.nonzero(m)[1].mean()
                ref_ox, ref_oy = ox, oy
            else:
                dx, dy = _best_overlap(ref, m, part="upper")
                ox, oy = ref_ox + dx, ref_oy + dy
        else:
            raise ValueError(xreg)
        offs.append((float(ox), float(oy)))
    return offs


def _rear_edge(mask: np.ndarray, thr: float) -> int:
    """First column (from the left) where the silhouette is taller than thr."""
    col = mask.sum(axis=0)
    return int(np.argmax(col > thr))


def _best_overlap(ref: np.ndarray, cur: np.ndarray, part: str = "lower"):
    """Shift (dx, dy) to add to cur coordinates so that part of its silhouette best covers ref's.

    part="lower": ignore head / raised paws and lock on the seated base (sitting actions).
    part="upper": ignore the legs and lock on back, torso and head (walking).
    """
    def keep(m):
        out = m.astype(np.float32).copy()
        if part == "lower":
            out[: int(m.shape[0] * 0.45)] = 0
        else:
            out[int(m.shape[0] * 0.5):] = 0
        return out
    a, b = keep(ref), keep(cur)
    cc = signal.correlate(a, b, mode="full", method="fft")
    # restrict to plausible shifts: bottoms (or tops) roughly aligned, horizontal within half a body
    dy0 = ref.shape[0] - cur.shape[0] if part == "lower" else 0
    ys = np.arange(cc.shape[0]) - (b.shape[0] - 1)
    xs = np.arange(cc.shape[1]) - (b.shape[1] - 1)
    ok = (np.abs(ys - dy0)[:, None] <= 12) & (np.abs(xs - (ref.shape[1] - cur.shape[1]) / 2)[None, :] <= ref.shape[1] * 0.5)
    cc = np.where(ok, cc, -1)
    iy, ix = np.unravel_index(int(np.argmax(cc)), cc.shape)
    return int(xs[ix]), int(ys[iy])


def place(poses, offs, pad: int = 6):
    """Draw all poses on one shared canvas. Returns (frames, anchor_x, ground_y)."""
    x0 = min(ox for (ox, oy) in offs)
    y0 = min(oy for (ox, oy) in offs)
    x1 = max(ox + p["img"].width for p, (ox, oy) in zip(poses, offs))
    y1 = max(oy + p["img"].height for p, (ox, oy) in zip(poses, offs))
    x0, y0 = int(np.floor(x0)) - pad, int(np.floor(y0)) - pad
    w, h = int(np.ceil(x1)) + pad - x0, int(np.ceil(y1)) + pad - y0
    frames = []
    for p, (ox, oy) in zip(poses, offs):
        c = Image.new("RGBA", (w, h), (0, 0, 0, 0))
        c.alpha_composite(p["img"], (int(round(ox)) - x0, int(round(oy)) - y0))
        frames.append(c)
    return frames, -x0, -y0  # canvas x of the anchor column, canvas y of the ground line


def ycc(rgb):
    r, g, b = rgb[..., 0], rgb[..., 1], rgb[..., 2]
    y = 0.299 * r + 0.587 * g + 0.114 * b
    return np.stack([y, (b - y) * 0.564, (r - y) * 0.713], axis=-1)


def rgb_from_ycc(v):
    y, cb, cr = v[..., 0], v[..., 1], v[..., 2]
    r = y + cr / 0.713
    b = y + cb / 0.564
    g = (y - 0.299 * r - 0.114 * b) / 0.587
    return np.stack([r, g, b], axis=-1)


def colour_stats(im: Image.Image):
    arr = np.asarray(im.convert("RGBA")).astype(np.float32)
    m = arr[..., 3] > 200
    v = ycc(arr[..., :3])[m]
    return v.mean(axis=0), v.std(axis=0)


def colour_match(frames, ref_stats, strength: float = 0.9, per_frame: float = 0.5, gain_lo: float = 0.92, gain_hi: float = 1.12):
    """Match luma/chroma mean and spread to the reference photo.

    The row is matched as a whole; `per_frame` additionally pulls every frame's own
    mean towards the row mean, which removes brightness flicker between frames.
    """
    ref_mean, ref_std = ref_stats
    arrs = [np.asarray(f).astype(np.float32) for f in frames]
    vs = [ycc(a[..., :3]) for a in arrs]
    ms = [a[..., 3] > 200 for a in arrs]
    pooled = np.concatenate([v[m] for v, m in zip(vs, ms)])
    row_mean, row_std = pooled.mean(axis=0), pooled.std(axis=0)
    gain = np.clip(ref_std / np.maximum(row_std, 1e-3), gain_lo, gain_hi)
    gain = 1 + (gain - 1) * strength
    out = []
    for a, v, m in zip(arrs, vs, ms):
        f_mean = v[m].mean(axis=0)
        src_mean = row_mean + (f_mean - row_mean) * per_frame
        dst_mean = src_mean + (ref_mean - row_mean) * strength - (src_mean - row_mean) * 0  # keep row offset only
        w = (v - src_mean) * gain + dst_mean
        rgb = np.clip(rgb_from_ycc(w), 0, 255)
        res = np.concatenate([rgb, a[..., 3:4]], axis=-1).astype(np.uint8)
        res[a[..., 3] == 0] = 0
        out.append(Image.fromarray(res, "RGBA"))
    return out, dict(row_mean=row_mean.tolist(), row_std=row_std.tolist(), gain=gain.tolist())


def black_level(frames, ref, upto: float = 130.0, most: float = 30.0):
    """A drawing model often makes black fur a little greyer in one grid than in the next.  Mean and spread do not show it on a
    pet that is mostly white, so the darkest tenth of the dark fur is brought to where the approved base has it; everything lighter than
    `upto` stays as it is.  Returns (frames, how much was taken out)."""
    def dark(im):
        a = np.asarray(im.convert("RGBA")).astype(np.float32); y = ycc(a[..., :3])[..., 0]; m = a[..., 3] > 200
        return y[m & (y < 110)], int(m.sum())
    r, rn = dark(ref); parts = [dark(f) for f in frames]; pool = np.concatenate([p for p, _ in parts])
    if len(r) < 0.04 * rn or len(pool) < 0.04 * sum(n for _, n in parts):
        return frames, [0.0]
    low = float(np.percentile(pool, 10)); lift = min(low - float(np.percentile(r, 10)), most)
    if lift < 2:
        return frames, [0.0]
    out = []
    for f in frames:
        a = np.asarray(f).astype(np.float32); y = ycc(a[..., :3])[..., :1]
        a[..., :3] = np.clip(a[..., :3] - lift * np.clip((upto - y) / (upto - low), 0, 1), 0, 255)
        res = a.astype(np.uint8); res[res[..., 3] == 0] = 0
        out.append(Image.fromarray(res, "RGBA"))
    return out, [round(lift, 1)]


def stabilize(frames, sigma_motion: float = 5.0, thr: float = 9.0, sigma_detail: float = 2.0, ref_index: int = 0):
    """Stop fur 'boiling': where a frame does not really move relative to the reference
    frame, keep its own soft shading but take the fine fur detail from the reference frame."""
    arrs = [np.asarray(f).astype(np.float32) for f in frames]
    ref = arrs[ref_index]

    def low(a, s):
        al = a[..., 3:4] / 255.0
        num = ndimage.gaussian_filter(a[..., :3] * al, (s, s, 0))
        den = ndimage.gaussian_filter(al, (s, s, 0))
        return num / np.maximum(den, 1e-3), den

    ref_low_m, _ = low(ref, sigma_motion)
    ref_low_d, _ = low(ref, sigma_detail)
    ref_detail = ref[..., :3] - ref_low_d
    out = []
    stats = []
    for i, a in enumerate(arrs):
        if i == ref_index:
            out.append(frames[i])
            stats.append(0.0)
            continue
        low_m, _ = low(a, sigma_motion)
        diff = np.abs(low_m - ref_low_m).max(axis=-1)
        adiff = np.abs(ndimage.gaussian_filter(a[..., 3], 2.0) - ndimage.gaussian_filter(ref[..., 3], 2.0))
        moving = (diff > thr) | (adiff > 40)
        moving = ndimage.binary_dilation(moving, iterations=6)
        w = ndimage.gaussian_filter(moving.astype(np.float32), 4.0)[..., None]  # 1 = moving
        low_d, _ = low(a, sigma_detail)
        still = low_d + ref_detail
        rgb = a[..., :3] * w + still * (1 - w)
        alpha = a[..., 3:4] * w + ref[..., 3:4] * (1 - w)
        res = np.concatenate([np.clip(rgb, 0, 255), np.clip(alpha, 0, 255)], axis=-1).astype(np.uint8)
        res[res[..., 3] == 0] = 0
        out.append(Image.fromarray(res, "RGBA"))
        solid = a[..., 3] > 128
        stats.append(float((w[..., 0][solid] > 0.5).mean()) if solid.any() else 0.0)
    return out, stats


def normalise_area(poses, limit: float = 0.2):
    """Give every pose the row's median silhouette area (removes size jitter between frames)."""
    areas = np.array([float(solid_mask(p["img"]).sum()) for p in poses])
    med = float(np.median(areas))
    factors = []
    for p, a in zip(poses, areas):
        f = float(np.sqrt(med / a))
        if abs(f - 1) < 0.004 or abs(f - 1) > limit:
            factors.append(1.0)
            continue
        w, h = p["img"].size
        nw, nh = max(1, round(w * f)), max(1, round(h * f))
        cx, by = p["x0"] + w / 2, p["y0"] + h
        p["img"] = premult_resize(p["img"], (nw, nh))
        p["x0"], p["y0"] = int(round(cx - nw / 2)), int(round(by - nh))
        factors.append(round(f, 4))
    return factors


def process(state: str, strip_path: str, out_dir: str, ref_path: str, **opt):
    """strip_path may be several strips joined by '+' (frames split evenly between them)."""
    cfg = dict(ROWS[state])
    cfg.update(opt)
    n = int(cfg["n"])
    paths = strip_path.split("+")
    per = n // len(paths)
    poses, modes, slot_w = [], [], None
    for k, path in enumerate(paths):
        strip = clean_alpha(load_rgba(path), lo=int(cfg.get("alpha_lo", 16)), hi=245)
        grid = tuple(int(v) for v in str(cfg["grid"]).split("x")) if cfg.get("grid") else None  # rows x cols
        got, mode = extract_poses(strip, per, grid=grid)
        slot_w = strip.width / (grid[1] if grid else per)
        for j, g in enumerate(got):
            g["slot"] = j % grid[1] if grid else j  # column inside its own strip / grid row
            g["grow"] = j // grid[1] if grid else 0  # grid row
            g["strip"] = k
        if k > 0:  # bring later strips to the size of the first one
            a0 = np.median([solid_mask(p["img"]).sum() for p in poses[:per]])
            a1 = np.median([solid_mask(p["img"]).sum() for p in got])
            f = float(np.sqrt(a0 / a1))
            if cfg.get("scales"):  # scales=1,0.97: explicit factor per strip (area is a poor guide when the poses differ)
                f = float(str(cfg["scales"]).split(",")[k])
            if 0.004 < abs(f - 1) < 0.35:
                for g in got:
                    w, h = g["img"].size
                    g["img"] = premult_resize(g["img"], (max(1, round(w * f)), max(1, round(h * f))))
            modes.append(f"scale{f:.3f}")
        poses += got
        modes.append(mode)
    norm = None
    if str(cfg.get("norm", "0")) not in ("0", "False", "false"):
        norm = normalise_area(poses)
    offs = register(poses, slot_w, cfg["xreg"], cfg["yreg"], lift=float(cfg.get("lift", 1.0)))
    if cfg.get("even_paws") in ("left", "right"):
        offs = even_paws(poses, offs, cfg["even_paws"])
    frames, ax, gy = place(poses, offs)
    if cfg["xreg"] in ("rear", "hind"):
        # the origin is the rear edge / the hind paws; move the anchor to the middle of the first pose's body
        m0 = solid_mask(poses[0]["img"])
        thr = 0.42 * min(int(solid_mask(p["img"]).sum(axis=0).max()) for p in poses)
        re0 = _rear_edge(m0, thr)
        ax += offs[0][0] + re0 + (m0.shape[1] - re0) / 2
    ref = clean_alpha(load_rgba(ref_path))
    frames, cm = colour_match(frames, colour_stats(ref), float(cfg.get("strength", 0.9)), float(cfg.get("per_frame", 0.5)),
                               float(cfg.get("gain_lo", 0.92)), float(cfg.get("gain_hi", 1.12)))
    frames, cm["black_out"] = black_level(frames, ref)
    drawn = list(frames); moved = None
    if str(cfg.get("stabilize", "0")) not in ("0", "False", "false"):
        frames, moved = stabilize(frames, thr=float(cfg.get("thr", 9.0)))
    static_share = static_w = None
    if str(cfg.get("static", "0")) not in ("0", "False", "false"):
        from stabilize import PRESET_WIDE, stabilize_static
        rects = lambda key: [tuple(float(v) for v in r.split(",")) for r in str(cfg.get(key, "")).split(";") if r]
        kw = dict(PRESET_WIDE) if str(cfg["static"]) == "2" else {}  # static=2: wide preset; pin= / free= rectangles
        for k_ in ("sigma", "thr", "grow", "feather", "open_it"):  # ssigma= sthr= ...: tune for dark or pale coats
            if "s" + k_ in cfg:
                kw[k_] = type(dict(sigma=1.0, thr=1.0, grow=1, feather=1.0, open_it=1)[k_])(float(cfg["s" + k_]))
        fixed, static_w, static_share = stabilize_static(frames, pin=rects("pin"), free=rects("free"), **kw)
        if static_share >= 0.08:
            frames = fixed
        else:
            static_w = None
    if str(cfg.get("lock", "0")) not in ("0", "False", "false"):
        from stabilize import lock_core
        frames, static_w, static_share = lock_core(frames)
    blink = None
    if state == "idle8" and n == 8:
        from blink import give_back, lids
        mask, blink = lids(drawn)
        if blink:
            frames, lid = give_back(frames, drawn, mask)
            if static_w is not None:
                static_w = static_w * (1 - lid)
    if cfg["xreg"] == "top":
        # Frames were stacked torso-on-torso, so the lowest paw of each frame ends a few pixels above or below
        # the ground line. Those differences are drawing noise, not a real body bob (they do not repeat with the
        # steps), so all frames get the same shift: the torso stays perfectly level and no paw is off by more
        # than a pixel or two.
        drops = [-(oy + p["img"].height) for p, (ox, oy) in zip(poses, offs)]  # > 0: paws float above the ground
        drop = int(round(float(np.median(drops))))
        if drop:
            def slide(im):
                c = Image.new(im.mode, im.size, 0)
                c.paste(im.crop((0, 0, im.width, im.height - drop)), (0, drop)) if drop > 0 else c.paste(im.crop((0, -drop, im.width, im.height)), (0, 0))
                return c
            frames = [slide(f) for f in frames]
            if static_w is not None:
                static_w = np.asarray(slide(Image.fromarray(static_w.astype(np.float32), "F")))
    for pair in str(cfg.get("same", "")).split(","):
        if ":" in pair:  # same=2:0 -> frame 2 is drawn with frame 0's pixels (identical poses must not flicker)
            dst, src = (int(v) for v in pair.split(":"))
            frames[dst] = frames[src].copy()
    rep = int(cfg.get("repeat", 1))
    frames = frames * rep
    pad_to = int(cfg.get("pad_to", 0))
    if pad_to > len(frames):
        # hold the last pose, with a very slight breathing stretch so it does not look frozen
        last, extra = frames[-1], pad_to - len(frames)
        amp = float(cfg.get("breathe", 0.012))
        w, h = last.size
        gy = int(round(-min(oy for (_, oy) in offs))) + 6  # ground line inside the canvas (pad = 6)
        for k in range(1, extra + 1):
            f = 1 + amp * float(np.sin(np.pi * k / (extra + 1)))
            nh = max(1, int(round(gy * f)))
            top = premult_resize(last.crop((0, 0, w, gy)), (w, nh))
            c = Image.new("RGBA", (w, h), (0, 0, 0, 0))
            c.alpha_composite(top.crop((0, max(0, nh - gy), w, nh)), (0, max(0, gy - nh)))
            c.alpha_composite(last.crop((0, gy, w, h)), (0, gy))
            frames.append(c)
    d = os.path.join(out_dir, cfg.get("name", state))
    os.makedirs(d, exist_ok=True)
    for old in os.listdir(d):
        if old.endswith(".png"):
            os.remove(os.path.join(d, old))
    for i, f in enumerate(frames):
        f.save(os.path.join(d, f"{i:02d}.png"))
    wpath = os.path.join(d, "static_w.pgm")  # where the body never moves (used again after in-betweening)
    if static_w is not None:
        Image.fromarray((np.clip(static_w, 0, 1) * 255).astype(np.uint8), "L").save(wpath)
    elif os.path.exists(wpath):
        os.remove(wpath)
    sizes = [p["img"].size for p in poses]
    dur = cfg["dur"]
    if isinstance(dur, str):  # dur=200,160,200,160 on the command line
        dur = [int(v) for v in dur.split(",")]
    if len(dur) != len(frames):
        raise ValueError(f"{state}: {len(frames)} frames but {len(dur)} durations")
    meta = dict(state=state, n=len(frames), durations=dur, split="+".join(modes), canvas=frames[0].size, anchor_x=ax, ground_y=gy,
                xreg=cfg["xreg"], yreg=cfg["yreg"], pose_sizes=sizes, pose_xy=[(p["x0"], p["y0"]) for p in poses],
                offsets=offs, colour=cm, moved=moved, norm=norm, static_share=static_share, strips=[os.path.basename(x) for x in paths])
    with open(os.path.join(d, "meta.json"), "w") as fh:
        json.dump(meta, fh, indent=1)
    return meta


if __name__ == "__main__":
    state, strip_path, out_dir, ref_path = sys.argv[1:5]
    kv = dict(a.split("=", 1) for a in sys.argv[5:])
    m = process(state, strip_path, out_dir, ref_path, **kv)
    print(state, "split:", m["split"], "canvas:", m["canvas"], "sizes:", m["pose_sizes"])
    print(" offsets:", [(round(a, 1), round(b, 1)) for a, b in m["offsets"]], "static share:", m["static_share"])
    print(" colour:", {k: [round(x, 2) for x in v] for k, v in m["colour"].items()})
