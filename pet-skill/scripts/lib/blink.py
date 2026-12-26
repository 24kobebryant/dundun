"""The slow blink of quiet sitting: find it in the drawings, keep it through the smoothing, and see it in the finished frames.

The steps that keep the coat calm draw every part that hardly moves from one single picture.  An eyelid is so small, and so dark
in a dark face, that they take a blink for trembling fur and wipe it out: the pet then stares for ever, although the grid is right.
So the lids are looked for on their own.  What tells a lid from fur: it is small, well inside the head, and the eyes-closed picture differs
there from ALL the eyes-open pictures by much more than those differ from each other."""
import numpy as np
from PIL import Image
from scipy import ndimage

HEAD = 0.42            # the eyes are in this upper part of a sitting pet
STEP = 10.0            # grey levels (of 255) beyond the unrest of the coat
AREA = 16.0            # pixels of one lid on a pet 440 pixels high; seen: 68 and 73 on a narrow dark face, 340 to 500 on a cat, 2 on fur


def _grey(a):
    return ndimage.gaussian_filter(a[..., :3].astype(np.float32).mean(-1), 2.0)


def _patches(diff, solid):
    ys = np.nonzero(solid.any(1))[0]
    if len(ys) == 0:
        return np.zeros_like(solid), 0
    top, high = ys[0], ys[-1] - ys[0]
    ok = ndimage.binary_erosion(solid, iterations=6); ok[top + int(HEAD * high):] = False
    lab, k = ndimage.label((diff > STEP) & ok)
    area = ndimage.sum(np.ones_like(diff), lab, np.arange(1, k + 1)) if k else []
    keep = [i + 1 for i, s in enumerate(area) if s >= AREA * (high / 440.0) ** 2]
    at = {i: ndimage.center_of_mass(lab == i) for i in keep}      # two eyes, side by side: an ear that moves is one patch
    two = any(abs(at[i][0] - at[j][0]) < 0.05 * high and 0.04 * high < abs(at[i][1] - at[j][1]) < 0.3 * high for i in keep for j in keep if i < j)
    return (np.isin(lab, keep), len(keep)) if two else (np.zeros_like(solid), 0)


def lids(frames, shut=2, wide=(0, 4, 5, 6, 7)):
    """(mask, number of patches) of the eyelids in the 8 aligned drawings of idle8."""
    A = [np.asarray(f.convert("RGBA")) for f in frames]; g = [_grey(a) for a in A]
    op = np.stack([g[i] for i in wide]); mid = np.median(op, 0)
    solid = np.all([a[..., 3] > 240 for a in A], axis=0)
    return _patches(np.abs(g[shut] - mid) - np.abs(op - mid).max(0), solid)


def give_back(smoothed, drawn, mask, frames=(1, 2, 3)):
    """Paste the drawn lids into the smoothed pictures of the blink; every other picture and pixel stays as it is.
    Returns (pictures, weight of the lids): the frames added in between must not be held still there either."""
    w = np.clip(ndimage.gaussian_filter(ndimage.binary_dilation(mask, iterations=9).astype(np.float32), 3.0), 0, 1)[..., None]
    out = list(smoothed)
    for i in frames:
        a, b = (np.asarray(f.convert("RGBA")).astype(np.float32) for f in (smoothed[i], drawn[i]))
        c = a * (1 - w) + b * w; c[..., 3] = a[..., 3]
        out[i] = Image.fromarray(np.clip(c, 0, 255).astype(np.uint8), "RGBA")
    return out, w[..., 0]


def shut_frames(frames, reach=8):
    """The frames of a finished quiet row in which the eyes are shut: [] = the pet never blinks.  Works on pixels alone."""
    A = [np.asarray(f.convert("RGBA")) for f in frames]
    if len(A) < 2:
        return []
    ys = np.nonzero((A[0][..., 3] > 128).any(1))[0]; h0, h1 = ys[0], ys[0] + int(HEAD * (ys[-1] - ys[0]))
    g = []
    for a in A:                                          # breathing lifts the head by a few pixels: put it back
        x = _grey(a); al = a[..., 3]
        if g:
            best = min(range(-reach, reach + 1), key=lambda d: float(np.abs(np.roll(x, d, 0)[h0 + reach:h1] - g[0][h0 + reach:h1])[A[0][h0 + reach:h1, :, 3] > 240].mean()))
            x, al = np.roll(x, best, 0), np.roll(al, best, 0)
        g.append(x)
    G = np.stack(g); mid = G[0] if len(G) < 8 else np.median(G[:: max(1, len(G) // 40)], 0)
    unrest = np.zeros_like(mid) if len(G) < 8 else np.percentile(np.abs(G - mid), 75, axis=0)
    solid = np.all([a[..., 3] > 240 for a in A[:: max(1, len(A) // 12)]], axis=0)
    return [i for i, x in enumerate(G) if _patches(np.abs(x - mid) - unrest, solid)[1]]
