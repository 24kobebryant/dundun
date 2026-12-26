"""Sprite helpers for the desktop pet pipeline (Pillow + numpy only)."""
from __future__ import annotations

import numpy as np
from PIL import Image, ImageFilter

CELL_W, CELL_H = 192, 208
SAFE_W, SAFE_H = 182, 198


def load_rgba(path: str) -> Image.Image:
    return Image.open(path).convert("RGBA")


def clean_alpha(im: Image.Image, lo: int = 16, hi: int = 245) -> Image.Image:
    """Drop faint alpha noise and make near-opaque pixels fully opaque."""
    arr = np.asarray(im.convert("RGBA")).copy()
    a = arr[..., 3]
    a[a < lo] = 0
    a[a > hi] = 255
    arr[a == 0, :3] = 0
    return Image.fromarray(arr, "RGBA")


def alpha_bbox(im: Image.Image, thresh: int = 16):
    a = np.asarray(im.getchannel("A"))
    ys, xs = np.nonzero(a > thresh)
    if len(xs) == 0:
        return None
    return int(xs.min()), int(ys.min()), int(xs.max()) + 1, int(ys.max()) + 1


def keep_main_blob(im: Image.Image, seed=None) -> Image.Image:
    """Keep only the blob connected to the alpha centroid (or to `seed`)."""
    arr = np.asarray(im.convert("RGBA")).copy()
    fg = arr[..., 3] > 0
    if not fg.any():
        return im
    if seed is None:
        ys, xs = np.nonzero(fg)
        seed = (int(xs.mean()), int(ys.mean()))
    sx, sy = seed
    if not fg[sy, sx]:
        return im
    keep = np.zeros_like(fg)
    keep[sy, sx] = True
    while True:
        g = keep.copy()
        g[1:, :] |= keep[:-1, :]
        g[:-1, :] |= keep[1:, :]
        g[:, 1:] |= keep[:, :-1]
        g[:, :-1] |= keep[:, 1:]
        g &= fg
        if g.sum() == keep.sum():
            break
        keep = g
    arr[~keep] = 0
    return Image.fromarray(arr, "RGBA")


def split_strip(strip: Image.Image, n: int, min_col_px: int = 3, alpha_thresh: int = 128):
    """Split a horizontal strip into n pose boxes using empty-column gaps.

    Returns a list of (x0, x1) column ranges, left to right. Falls back to equal
    slots when n separate runs cannot be found.
    """
    a = np.asarray(strip.getchannel("A"))
    occupied = (a > alpha_thresh).sum(axis=0) >= min_col_px
    runs = []
    start = None
    for x, on in enumerate(occupied):
        if on and start is None:
            start = x
        elif not on and start is not None:
            runs.append((start, x))
            start = None
    if start is not None:
        runs.append((start, len(occupied)))
    # merge runs separated by tiny gaps (thin whisker gaps etc.)
    merged = []
    for r in runs:
        if merged and r[0] - merged[-1][1] <= 6:
            merged[-1] = (merged[-1][0], r[1])
        else:
            merged.append(r)
    merged.sort(key=lambda r: r[1] - r[0], reverse=True)
    if len(merged) < n:
        w = strip.width / n
        return [(round(i * w), round((i + 1) * w)) for i in range(n)], "slots"
    picked = sorted(merged[:n])
    return picked, "components"


def masked_stats(im: Image.Image, mask: np.ndarray | None = None):
    arr = np.asarray(im.convert("RGBA")).astype(np.float32)
    m = arr[..., 3] > 200
    if mask is not None:
        m &= mask
    px = arr[..., :3][m]
    return px.mean(axis=0), px.std(axis=0)


def color_match(im: Image.Image, ref_mean, ref_std, strength: float = 1.0) -> Image.Image:
    """Shift/scale colours of opaque pixels so mean/std match a reference."""
    arr = np.asarray(im.convert("RGBA")).astype(np.float32)
    mean, std = masked_stats(im)
    gain = np.where(std > 1e-3, np.asarray(ref_std) / std, 1.0)
    gain = 1.0 + (gain - 1.0) * strength
    out = (arr[..., :3] - mean) * gain + (mean + (np.asarray(ref_mean) - mean) * strength)
    arr[..., :3] = np.clip(out, 0, 255)
    return Image.fromarray(arr.astype(np.uint8), "RGBA")


def fit_row_to_cells(poses: list[Image.Image], pad: int = 4, anchor: str = "bottom"):
    """Scale a row of pose images (same canvas size, already registered) into cells.

    One scale for the whole row; poses keep their relative position.
    """
    boxes = [alpha_bbox(p) for p in poses]
    boxes = [b for b in boxes if b]
    x0 = min(b[0] for b in boxes) - pad
    y0 = min(b[1] for b in boxes) - pad
    x1 = max(b[2] for b in boxes) + pad
    y1 = max(b[3] for b in boxes) + pad
    w, h = x1 - x0, y1 - y0
    s = min(SAFE_W / w, SAFE_H / h)
    tw, th = max(1, round(w * s)), max(1, round(h * s))
    cells = []
    for p in poses:
        view = Image.new("RGBA", (w, h), (0, 0, 0, 0))
        view.alpha_composite(p, (-x0, -y0)) if x0 >= 0 and y0 >= 0 else view.paste(p, (-x0, -y0))
        small = premult_resize(view, (tw, th))
        cell = Image.new("RGBA", (CELL_W, CELL_H), (0, 0, 0, 0))
        oy = CELL_H - th - (CELL_H - SAFE_H) // 2 if anchor == "bottom" else (CELL_H - th) // 2
        cell.alpha_composite(small, ((CELL_W - tw) // 2, oy))
        cells.append(cell)
    return cells, s


def premult_resize(im: Image.Image, size, resample=Image.LANCZOS) -> Image.Image:
    """Resize with premultiplied alpha so edges do not pick up dark/colour fringes."""
    arr = np.asarray(im.convert("RGBA")).astype(np.float32)
    a = arr[..., 3:4] / 255.0
    pm = np.concatenate([arr[..., :3] * a, arr[..., 3:4]], axis=-1)
    chans = [Image.fromarray(pm[..., i]).resize(size, resample) for i in range(4)]
    out = np.stack([np.asarray(c) for c in chans], axis=-1)
    alpha = np.clip(out[..., 3:4], 0, 255)
    rgb = np.where(alpha > 0.5, out[..., :3] / np.maximum(alpha / 255.0, 1e-4), 0)
    res = np.concatenate([np.clip(rgb, 0, 255), alpha], axis=-1).astype(np.uint8)
    return Image.fromarray(res, "RGBA")


def feather_mask(mask: np.ndarray, grow: int = 3, blur: float = 2.5) -> np.ndarray:
    """Binary mask -> soft float mask (0..1)."""
    m = Image.fromarray((mask * 255).astype(np.uint8))
    if grow > 0:
        m = m.filter(ImageFilter.MaxFilter(grow * 2 + 1))
    if blur > 0:
        m = m.filter(ImageFilter.GaussianBlur(blur))
    return np.asarray(m).astype(np.float32) / 255.0


def save_gif(frames: list[Image.Image], durations: list[int], path: str, bg=(236, 240, 245)):
    """Composite RGBA frames on a flat background and save a looping GIF."""
    flat = []
    for f in frames:
        b = Image.new("RGBA", f.size, bg + (255,))
        b.alpha_composite(f)
        flat.append(b.convert("RGB"))
    pal = flat[0].quantize(colors=255, method=Image.MEDIANCUT, dither=Image.NONE)
    q = [f.quantize(palette=pal, dither=Image.NONE) for f in flat]
    q[0].save(path, save_all=True, append_images=q[1:], duration=durations, loop=0, optimize=False, disposal=1)
