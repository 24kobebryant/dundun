"""Experimental: keep one reference body and take only the really moving parts from each frame."""
import os, sys
import numpy as np
from PIL import Image
from scipy import ndimage


def premult(a):
    out = a.copy()
    out[..., :3] *= a[..., 3:4] / 255.0
    return out


def unpremult(p):
    al = np.clip(p[..., 3:4], 0, 255)
    rgb = np.where(al > 0.5, p[..., :3] / np.maximum(al / 255.0, 1e-4), 0)
    return np.concatenate([np.clip(rgb, 0, 255), al], axis=-1)


def stabilize_body(frames, sigma=12.0, thr=14.0, grow=8, feather=6.0, ref_index=0, return_masks=False):
    arrs = [premult(np.asarray(f).astype(np.float32)) for f in frames]
    ref = arrs[ref_index]
    low_ref = ndimage.gaussian_filter(ref, (sigma, sigma, 0))
    out, masks, fr = [], [], []
    for i, a in enumerate(arrs):
        if i == ref_index:
            out.append(frames[i]); masks.append(np.zeros(a.shape[:2], np.float32)); fr.append(0.0)
            continue
        low = ndimage.gaussian_filter(a, (sigma, sigma, 0))
        diff = np.abs(low - low_ref).max(axis=-1)
        moving = diff > thr
        moving = ndimage.binary_opening(moving, iterations=2)
        moving = ndimage.binary_dilation(moving, iterations=grow)
        w = ndimage.gaussian_filter(moving.astype(np.float32), feather)[..., None]
        res = unpremult(a * w + ref * (1 - w)).astype(np.uint8)
        res[res[..., 3] == 0] = 0
        out.append(Image.fromarray(res, "RGBA"))
        masks.append(w[..., 0])
        solid = (a[..., 3] > 128) | (ref[..., 3] > 128)
        fr.append(round(float((w[..., 0][solid] > 0.5).mean()), 3))
    return (out, fr, masks) if return_masks else (out, fr)


if __name__ == "__main__":
    src, dst = sys.argv[1], sys.argv[2]
    kw = {k: float(v) for k, v in (a.split("=") for a in sys.argv[3:])}
    if "grow" in kw: kw["grow"] = int(kw["grow"])
    if "ref_index" in kw: kw["ref_index"] = int(kw["ref_index"])
    names = sorted(f for f in os.listdir(src) if f.endswith(".png"))
    frames = [Image.open(os.path.join(src, n)).convert("RGBA") for n in names]
    out, fr, masks = stabilize_body(frames, return_masks=True, **kw)
    os.makedirs(dst, exist_ok=True)
    for n, o in zip(names, out):
        o.save(os.path.join(dst, n))
    # mask sheet
    w, h = frames[0].size
    sheet = Image.new("RGB", (w * len(frames), h * 2), (236, 240, 245))
    for i, (o, m) in enumerate(zip(out, masks)):
        b = Image.new("RGBA", (w, h), (236, 240, 245, 255)); b.alpha_composite(o)
        sheet.paste(b.convert("RGB"), (i * w, 0))
        red = np.asarray(b.convert("RGB")).astype(np.float32)
        red[..., 0] = red[..., 0] * (1 - m * 0.6) + 255 * m * 0.6
        red[..., 1:] *= (1 - m * 0.5)[..., None]
        sheet.paste(Image.fromarray(red.astype(np.uint8)), (i * w, h))
    sheet.save(dst.rstrip("/") + "-masks.jpg", quality=88)
    print(src, "moving fraction:", fr, sheet.size)


def stabilize_static(frames, sigma=12.0, thr=14.0, grow=10, feather=7.0, ref_index=0, open_it=2, fill=True,
                     min_island=0.0, pin=(), free=()):
    """Parts of the body that stay put in EVERY frame of the row are drawn from one reference
    frame, so their fur cannot flicker. The mask is the same for all frames (no moving seams).

    The defaults are the first version (cautious: about a quarter of a sitting cat gets pinned).
    PRESET_WIDE ignores thin bands of difference along the outline, which are only the generator
    redrawing the contour a few pixels off, and pins about half of the cat.
    pin / free: rectangles (x0, y0, x1, y1 as fractions of the canvas) that are forced static / moving."""
    arrs = [premult(np.asarray(f).astype(np.float32)) for f in frames]
    ref = arrs[ref_index]
    low_ref = ndimage.gaussian_filter(ref, (sigma, sigma, 0))
    union = np.zeros(ref.shape[:2], bool)
    for i, a in enumerate(arrs):
        if i == ref_index:
            continue
        low = ndimage.gaussian_filter(a, (sigma, sigma, 0))
        moving = np.abs(low - low_ref).max(axis=-1) > thr
        union |= ndimage.binary_opening(moving, iterations=open_it)
    union = ndimage.binary_closing(union, iterations=6)
    if fill:
        union = ndimage.binary_fill_holes(union)
    union = ndimage.binary_dilation(union, iterations=grow)
    H, W = union.shape
    box = lambda r: (slice(int(r[1] * H), int(np.ceil(r[3] * H))), slice(int(r[0] * W), int(np.ceil(r[2] * W))))
    for r in pin:
        union[box(r)] = False
    for r in free:
        union[box(r)] = True
    anywhere = np.zeros_like(union)
    for a in arrs:
        anywhere |= a[..., 3] > 8
    static = ~union & anywhere
    static = ndimage.binary_opening(static, iterations=4)  # drop slivers
    if min_island > 0:  # a small calm patch in the middle of a moving head is not a static body part
        lab, k = ndimage.label(static)
        if k > 1:
            areas = np.asarray(ndimage.sum(static, lab, np.arange(1, k + 1)))
            static = np.isin(lab, np.nonzero(areas >= min_island * areas.max())[0] + 1)
    w = ndimage.gaussian_filter(static.astype(np.float32), feather)
    w = np.clip((w - 0.5) * 2, 0, 1)[..., None]  # only well inside the static area
    out = []
    for i, a in enumerate(arrs):
        if i == ref_index:
            out.append(frames[i])
            continue
        res = unpremult(a * (1 - w) + ref * w).astype(np.uint8)
        res[res[..., 3] == 0] = 0
        out.append(Image.fromarray(res, "RGBA"))
    solid = ref[..., 3] > 128
    return out, w[..., 0], round(float((w[..., 0][solid] > 0.5).mean()), 3)


PRESET_WIDE = dict(sigma=8.0, thr=30.0, open_it=7, grow=9, feather=6.0, fill=False, min_island=0.1)


def lock_core(frames, ref_index=0, erode=10, feather=5.0):
    """For frames registered on a rigid part (the torso of a walking cat): the area that lies inside the
    silhouette in EVERY frame, a few pixels in from its edge, is drawn from one reference frame.
    The generator redraws the stripes a little differently in every frame; without this the fur 'boils'.
    Returns (frames, weight mask, share of the reference silhouette that is locked)."""
    arrs = [premult(np.asarray(f).astype(np.float32)) for f in frames]
    core = np.ones(arrs[0].shape[:2], bool)
    for a in arrs:
        core &= a[..., 3] > 200
    core = ndimage.binary_erosion(core, iterations=erode)
    core = ndimage.binary_opening(core, iterations=6)  # drop thin bridges (upper legs)
    w = ndimage.gaussian_filter(core.astype(np.float32), feather)
    w = np.clip((w - 0.5) * 2, 0, 1)[..., None]
    ref = arrs[ref_index]
    out = []
    for i, a in enumerate(arrs):
        if i == ref_index:
            out.append(frames[i])
            continue
        res = unpremult(a * (1 - w) + ref * w).astype(np.uint8)
        res[res[..., 3] == 0] = 0
        out.append(Image.fromarray(res, "RGBA"))
    solid = ref[..., 3] > 128
    return out, w[..., 0], round(float((w[..., 0][solid] > 0.5).mean()), 3)
