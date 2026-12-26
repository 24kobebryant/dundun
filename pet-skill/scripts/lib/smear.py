"""Finds in-between frames that are a see-through mix of two poses instead of a pose.

The interpolator gives a clean picture when the two poses are close and fades one into the other when they are not
(a paw that leaves the ground, a tail that swings round).  A fade leaves see-through patches several pixels wide;
a clean frame is see-through only along its edge.  `smear` is the area of such patches in percent of the animal.
Accepted frames of one short-haired cat measured 0 to 0.3, frames a reviewer called ghosts 0.5 to 2.1.  Long loose fur is
see-through by itself (2 to 6), so an in-between is compared with the two poses it lies between.

The same fade inside the outline (a foreleg crossing the chest) leaves no see-through pixels, but the two fur patterns
cancel out: `washed` is the part of the animal, in percent, where the fur has lost nearly half of the detail that BOTH poses
have there.  On one tabby's roll, visible doubles measured 3.6 and more, clean frames under 3.
Long hair never lies quite the same in two drawings, so it loses more detail, and more of it is see-through, without any
double: on a long-haired dog clean turning, crouching and lying-down frames measured up to 8.7 and +0.8, doubles 11.7 and +1.2
to +1.6.  Leaving the clean ones out made the pet jump from one pose to the next in a single frame, which is far easier to see."""
import numpy as np

LIMIT = 0.4
LIMIT_WASHED = 3.5
LONG_COAT = 0.8             # a drawn pose with this much see-through fur of its own: long hair
LIMIT_LONG, LIMIT_WASHED_LONG = 0.9, 10.0


def smear(im, size=4):
    """size: patches narrower than this many pixels are edge, not smear (4 for an animal about 450 px tall)."""
    from scipy import ndimage
    a = np.asarray(im.getchannel("A"))
    soft = ndimage.binary_opening((a > 40) & (a < 215), np.ones((size, size)))
    return 100.0 * float(soft.sum()) / max(1, int((a > 128).sum()))


def detail(im):
    """(local fur detail, inside of the animal) of one picture."""
    from scipy import ndimage
    f = np.asarray(im).astype(np.float32)
    a = f[..., 3] > 200
    g = np.where(a, f[..., :3].mean(-1), 0)
    w = ndimage.gaussian_filter(a.astype(np.float32), 1.5)
    hp = np.abs(g - ndimage.gaussian_filter(g, 1.5) / np.maximum(w, 1e-3))
    inn = ndimage.binary_erosion(a, iterations=4)
    s = ndimage.uniform_filter(np.where(inn, hp, 0), 25) / np.maximum(ndimage.uniform_filter(inn.astype(np.float32), 25), .05)
    return s, inn


def washed(m, a, b):
    """m, a, b: results of detail() for the in-between and the poses on either side."""
    s, inn = m
    ref = np.minimum(a[0], b[0])
    return 100.0 * float((inn & (s < 0.55 * ref) & (ref > 2)).sum()) / max(1, int(inn.sum()))


def drop(mids, tick, a, b, ts=None, again=None, step=0.09, apart=0.1, note=None):
    """Leave the smeared ones out: the frame before each is shown longer instead (a quick cut, but every frame shown is
    a real pose).  ts: where each in-between lies on the way from a to b (0 to 1); again(times): what makes in-betweens for other places.
    With these a smeared one is first made again a little nearer to the drawing it is closer to, where the two poses mix less, and never half
    way: where one of three in-betweens was simply left out, a cat rose from its crouch in a single frame and everybody saw it.
    Returns (kept frames, their durations, extra time for the frame before the first of them)."""
    kept, durs, before = [], [], 0
    own = max(smear(a), smear(b)) if any(m is not None for m in mids) else 0.0
    limit, most = (LIMIT_LONG, LIMIT_WASHED_LONG) if own > LONG_COAT else (LIMIT, LIMIT_WASHED)
    da, db = (detail(a), detail(b)) if any(m is not None for m in mids) else (None, None)

    def clean(m):
        return smear(m) - own <= limit and washed(detail(m), da, db) <= most
    mids = list(mids); good = [m is not None and clean(m) for m in mids]              # None: not wanted at all (a review found it doubled), nothing is made in its place
    if ts is not None and again is not None and not all(good):
        at = [t if g else None for t, g in zip(ts, good)]
        for j, t in enumerate(ts):
            lo = max([q for q in at[:j] if q is not None], default=0.0); hi = min([q for q in at[j + 1:] if q is not None], default=1.0)
            for c in () if good[j] or mids[j] is None else [t - n * step if t <= 0.5 else t + n * step for n in (1, 2)]:
                if lo + apart <= c <= hi - apart and not 0.4 < c < 0.6:
                    m = again([round(c, 4)])[0]
                    if clean(m):
                        mids[j], good[j], at[j] = m, True, c
                        if note is not None:
                            note["again"] = note.get("again", 0) + 1
                        break
    for m, g in zip(mids, good):
        if g:
            kept.append(m); durs.append(tick)
        elif durs:
            durs[-1] += tick
        else:
            before += tick
    if note is not None:
        note["kept"] = [j for j, g in enumerate(good) if g]
    return kept, durs, before


def pinholes(al, ring=4, most=12, far=14, spots=False):
    """Tiny see-through spots with solid fur all round them: [(x, y)].  On the desktop they show as dots that flash up for one
    frame.  al: the alpha channel of a whole 2x sheet (ring, most and far are for that size).  spots: [(x, y, rows, columns, spot)] instead,
    the spot with one pixel of rim, within those rows and columns."""
    from scipy import ndimage
    lab, n = ndimage.label(al < 200, np.ones((3, 3)))
    area, out = np.bincount(lab.ravel()), []
    for i, s in enumerate(ndimage.find_objects(lab), 1):
        if area[i] > most:
            continue
        y, x = slice(max(0, s[0].start - ring), s[0].stop + ring), slice(max(0, s[1].start - ring), s[1].stop + ring)
        spot = ndimage.binary_dilation(lab[y, x] == i, np.ones((3, 3)))
        # solid close by, and still body further out: the slit between two legs that stand side by side is no hole
        cy, cx = (s[0].start + s[0].stop) // 2, (s[1].start + s[1].stop) // 2
        wide = al[max(0, cy - far):cy + far + 1, max(0, cx - far):cx + far + 1]
        if (al[y, x][~spot] > 245).mean() > 0.97 and (wide > 245).mean() > 0.88:
            out.append((int(s[1].start), int(s[0].start), y, x, spot) if spots else (int(s[1].start), int(s[0].start)))
    return out


def fill_pinholes(cells, k=2):
    """The cells of one action with their pinholes closed: (cells, how many holes).  A hole the size of a pinprick in the middle of the coat,
    in one frame and not in the frames beside it, is where two pictures were laid over each other and neither had fur.  It is filled with the
    colour of the fur round it.  A gap that is there frame after frame (between two paws) is left alone.  k: 2 for the 2x cells, 1 for the others."""
    size = dict(ring=4, most=12, far=14) if k == 2 else dict(ring=2, most=4, far=7)
    found = [pinholes(np.asarray(c.getchannel("A")), spots=True, **size) for c in cells]; out, n = [], 0
    for i, c in enumerate(cells):
        beside = [(u, v) for j in (i - 1, i + 1) if 0 <= j < len(cells) for u, v, *_ in found[j]]
        mine = [h for h in found[i] if all(abs(h[0] - u) + abs(h[1] - v) > 6 * k for u, v in beside)]
        if mine:
            a = np.array(c)
            for _, _, y, x, spot in mine:
                part = a[y, x]; fur = ~spot & (part[..., 3] > 245)
                if fur.any():
                    part[spot & (part[..., 3] < 250)] = np.append(part[fur][:, :3].mean(axis=0).round(), 255).astype(np.uint8)
            from PIL import Image
            c = Image.fromarray(a, "RGBA"); n += len(mine)
        out.append(c)
    return out, n
