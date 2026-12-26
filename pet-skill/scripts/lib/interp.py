"""In-between frames for RGBA sprites with RIFE (rife-ncnn-vulkan, CPU mode).

RIFE only understands opaque RGB images. Its v4 models build the new frame purely by moving
and blending input pixels, so colour and coverage stay consistent as long as both are moved
the same way. Every frame is therefore sent through twice, as two pictures that look almost
the same to the motion estimator:
  * pass 1: the sprite over black (premultiplied R, G, B), and
  * pass 2: the same premultiplied R and G, with the alpha channel in place of B.
Colour comes from pass 1, coverage from the B channel of pass 2.
(The first version interpolated a colour-bled image and a grey alpha image separately; the two
moved differently on fast paws and left flat colour patches there.)
"""
from __future__ import annotations

import hashlib
import os
import shutil
import subprocess
import tempfile

import numpy as np
from PIL import Image
from scipy import ndimage

def _default_rife():
    """setup.sh unpacks the tool into <skill>/tools/; RIFE_DIR overrides."""
    import glob
    tools = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "..", "tools")
    found = sorted(glob.glob(os.path.join(tools, "rife-ncnn-vulkan-*")))
    return found[-1] if found else ""


RIFE_DIR = os.environ.get("RIFE_DIR") or _default_rife()
RIFE_MODEL = os.environ.get("RIFE_MODEL", "rife-v4.6")
CACHE_DIR = os.environ.get("PETKIT_CACHE", os.path.join(tempfile.gettempdir(), "petkit-rife-cache"))  # "" switches it off


def bleed(im: Image.Image, thresh: int = 200) -> Image.Image:
    """RGB image where every non-solid pixel takes the colour of the nearest solid pixel."""
    arr = np.asarray(im.convert("RGBA"))
    solid = arr[..., 3] >= thresh
    if not solid.any():
        return Image.fromarray(arr[..., :3].copy(), "RGB")
    idx = ndimage.distance_transform_edt(~solid, return_distances=False, return_indices=True)
    rgb = arr[..., :3][idx[0], idx[1]]
    return Image.fromarray(rgb, "RGB")


def _pad(im: Image.Image, m: int = 64) -> Image.Image:
    """The CPU build of rife-ncnn-vulkan returns garbage unless both sides are multiples of 64."""
    w, h = im.size
    W, H = (w + m - 1) // m * m, (h + m - 1) // m * m
    if (W, H) == (w, h):
        return im
    c = Image.new("RGBA", (W, H), (0, 0, 0, 0))
    c.paste(im, (0, 0))
    return c


def _run(a_path: str, b_path: str, out_path: str, t: float, threads: int = 4, tta: bool = False, uhd: bool = False):
    cmd = [os.path.join(RIFE_DIR, "rife-ncnn-vulkan"), "-0", a_path, "-1", b_path, "-o", out_path,
           "-m", os.path.join(RIFE_DIR, RIFE_MODEL), "-g", "-1", "-s", f"{t:.4f}", "-j", f"1:{threads}:1"]
    if tta:
        cmd.append("-x")
    if uhd:
        cmd.append("-u")
    r = subprocess.run(cmd, capture_output=True, text=True)
    if r.returncode != 0 or not os.path.exists(out_path):
        raise RuntimeError(f"rife failed: {r.stderr[-400:]}")


def _passes(im: Image.Image):
    arr = np.asarray(im.convert("RGBA")).astype(np.float32)
    al = arr[..., 3:4] / 255.0
    pm = np.round(arr[..., :3] * al).astype(np.uint8)
    ga = pm.copy()
    ga[..., 2] = arr[..., 3].astype(np.uint8)
    return Image.fromarray(pm, "RGB"), Image.fromarray(ga, "RGB")


def _blue_fit(*ims: Image.Image):
    """Least-squares guess of a sprite's blue from its red and green (B = a*R + b*G + c)."""
    px = []
    for im in ims:
        arr = np.asarray(im.convert("RGBA")).astype(np.float32)
        px.append(arr[arr[..., 3] > 200][:, :3])
    px = np.concatenate(px) if px else np.zeros((0, 3), np.float32)
    if len(px) < 50:
        return 0.0, 0.5, 0.0
    A = np.c_[px[:, 0], px[:, 1], np.ones(len(px), np.float32)]
    coef, *_ = np.linalg.lstsq(A, px[:, 2], rcond=None)
    return tuple(float(c) for c in coef)


def _join(pm: Image.Image, ga: Image.Image, fit=(0.0, 0.5, 0.0), cut: int = 6) -> Image.Image:
    """Pass 2 (R, G, alpha) is taken as it is, so red, green and coverage always move together.
    Pass 1 only supplies how much blue goes with that red and green; where the two passes
    disagree about where a paw is, blue is guessed from red and green instead (fit)."""
    p = np.asarray(pm.convert("RGB")).astype(np.float32)
    g = np.asarray(ga.convert("RGB")).astype(np.float32)
    al = g[..., 2]
    rg1 = p[..., 0] + p[..., 1]
    rg2 = g[..., 0] + g[..., 1]
    trust = np.clip(rg1 / np.maximum(rg2, 1.0), 0, 1) * np.clip(rg2 / np.maximum(rg1, 1.0), 0, 1)
    trust = np.clip((trust - 0.5) * 4, 0, 1)  # 1 where both passes show the same thing
    blue1 = p[..., 2] / np.maximum(rg1, 1.0) * rg2
    guess = np.clip(fit[0] * g[..., 0] + fit[1] * g[..., 1] + fit[2] * al / 255.0, 0, 255)
    pmul = np.dstack([g[..., 0], g[..., 1], blue1 * trust + guess * (1 - trust)])
    pmul = np.minimum(pmul, 255.0)  # blue1 can come out a little above 255 on white fur; as coverage that would wrap round to 0: a hole
    al = np.maximum(al, pmul.max(axis=-1))  # coverage can never be less than the colour it carries
    rgb = np.where(al[..., None] > 0, pmul * 255.0 / np.maximum(al[..., None], 1.0), 0)
    out = np.dstack([np.clip(rgb, 0, 255), al]).round().astype(np.uint8)
    out[out[..., 3] < cut] = 0
    return Image.fromarray(out, "RGBA")


def between(a: Image.Image, b: Image.Image, ts, tta: bool = True, uhd: bool = False):
    """Frames at times ts (0 < t < 1) between RGBA frames a and b (same size).

    tta (the tool's -x switch) runs every pass flipped as well and averages; it is about five
    times slower but keeps fast paws in one piece much better, so it is on by default.
    Results are kept in CACHE_DIR, so changing only the timing of a plan costs nothing."""
    assert a.size == b.size
    size = a.size
    base = hashlib.sha1(a.tobytes() + b.tobytes() + f"{size}|{RIFE_MODEL}|{int(tta)}|{int(uhd)}|v5".encode()).hexdigest()
    paths = [os.path.join(CACHE_DIR, f"{base}-{t:.4f}.png") if CACHE_DIR else None for t in ts]
    out = [Image.open(p).convert("RGBA") if p and os.path.exists(p) else None for p in paths]
    if all(o is not None for o in out):
        return out
    fit = _blue_fit(a, b)
    a, b = _pad(a), _pad(b)
    d = tempfile.mkdtemp(prefix="rife-")
    try:
        for name, im in (("a", a), ("b", b)):
            pm, ga = _passes(im)
            pm.save(os.path.join(d, f"{name}_pm.png"))
            ga.save(os.path.join(d, f"{name}_ga.png"))
        for k, t in enumerate(ts):
            if out[k] is not None:
                continue
            for kind in ("pm", "ga"):
                _run(os.path.join(d, f"a_{kind}.png"), os.path.join(d, f"b_{kind}.png"),
                     os.path.join(d, f"o_{kind}{k}.png"), t, tta=tta, uhd=uhd)
            fr = _join(Image.open(os.path.join(d, f"o_pm{k}.png")), Image.open(os.path.join(d, f"o_ga{k}.png")), fit)
            out[k] = fr.crop((0, 0) + size)
            if paths[k]:
                os.makedirs(CACHE_DIR, exist_ok=True)
                out[k].save(paths[k])
        return out
    finally:
        shutil.rmtree(d, ignore_errors=True)
