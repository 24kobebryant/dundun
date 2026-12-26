"""Read the walk's geometry off the pet's own drawings, instead of typing it in per pet.

gait.py needs to know where things are on the canvas (leg roots, the seam between front and hind half, where the
head starts, the tail's centre line) and how this animal walks (stride length, where the paws land).  These were
numbers typed in for the first cat.  Here they come from two things every run already has:
  * the paw labels of the pose bank (paws.json), which say where planted paws were seen: the front-most planted
    paw of a pair is where that pair lands, the rear-most where it lifts off;
  * the outline of the reference drawing (the canon), which gives back line, belly line and tail.

Everything assumes the animal faces RIGHT (walk.py mirrors a left-facing bank before calling this).
Checked against the hand-set numbers of three cats (see references/walk.md); the positions agree within about
15 px on a 500 px wide body, except the head box, which was set by eye differently for each cat.
"""
from __future__ import annotations

import numpy as np
from scipy import ndimage

# the reference canvas all hand-set numbers in gait.py / walk_rig.py were read off (first cat)
REF = dict(hind_x=150.0, fore_x=352.0, top=68.0, ground=265.0)


def _planted(labels, which):
    pl, air = [], []
    for v in labels.values():
        for p in v.get(which, []):
            (pl if (len(p) > 2 and p[2] == "p") else air).append(float(p[0]))
    return np.asarray(pl), np.asarray(air)


def gait_model(labels, duty=0.59):
    """Stride from the labels.  land = where the front-most planted paws stand; stance = how far back planted paws
    are still seen.  The stride length itself cannot be seen in stills: it follows from the stance length and
    the share of the stride a walking cat's paw is on the ground (duty, about 0.6)."""
    land, stance = {}, {}
    for w in ("fore", "hind"):
        pl, _ = _planted(labels, w)
        if len(pl) < 6:
            raise ValueError(f"only {len(pl)} planted {w} paws labelled: too few to measure the stride")
        land[w] = 0.5 * (np.percentile(pl, 95) + pl.max())
        stance[w] = land[w] - 0.5 * (np.percentile(pl, 5) + pl.min())
    L = 0.5 * (stance["fore"] + stance["hind"]) / duty
    beta = {w: float(np.clip(stance[w] / L, 0.52, 0.68)) for w in stance}
    return dict(L=float(L), land={w: float(v) for w, v in land.items()}, beta=beta,
                stance={w: float(v) for w, v in stance.items()})


def outline(alpha):
    a = alpha > 128
    cols = a.any(0)
    top = np.where(cols, a.argmax(0), -1)
    bot = np.where(cols, a.shape[0] - 1 - a[::-1].argmax(0), -1)
    return a, cols, top, bot


def tail_line(alpha, hind_x, belly, top_y, ground, n=6, root=None, paws=()):
    """Centre line of the tail, base to tip.  The tail is the thin part of the outline behind the hind legs that
    reaches furthest back and is not a leg standing on the ground.  Returns None when nothing like that is found."""
    a = alpha > 128
    r = max(6, int(round(0.26 * (belly - top_y))))
    yy, xx = np.ogrid[-r:r + 1, -r:r + 1]
    disc = (xx * xx + yy * yy) <= r * r
    core = ndimage.binary_opening(a, structure=disc)
    lab, k = ndimage.label(core)
    if k == 0:
        return None
    sizes = ndimage.sum(core, lab, range(1, k + 1))
    core = lab == (1 + int(np.argmax(sizes)))                # the trunk (a thick tail tip can survive the opening)
    near = ndimage.binary_dilation(core, iterations=3)
    thin = a & ~near
    lab, k = ndimage.label(thin)
    best, pick, split = None, None, False
    for i in range(1, k + 1):
        m = lab == i
        ys, xs = np.nonzero(m)
        if xs.mean() > hind_x or len(xs) < 150:
            continue
        base = ndimage.binary_dilation(m, iterations=5) & core
        if not base.any():
            continue
        found = None

        def is_leg(c):                                       # it ends in a paw, or on the ground
            return np.nonzero(c.any(axis=1))[0].max() >= ground - 12 or any(
                c[max(0, int(y) - 24):int(y) + 4, max(0, int(x) - 12):int(x) + 13].any() for x, y in paws)
        if is_leg(m):
            # a leg stretched back, or a tail that hangs so close to the hind leg that both are one piece higher up:
            # below the place where they part, the tail is a piece of its own, and it reaches further back than the leg
            for yc in range(int(ys.min()), int(ys.max()), 4):
                low = m.copy(); low[:yc] = False
                l2, k2 = ndimage.label(low)
                for q in range(1, k2 + 1):
                    c = l2 == q
                    if c.sum() >= 150 and np.nonzero(c.any(axis=0))[0].min() <= xs.min() + 4 and not is_leg(c):
                        found = c
                if found is not None:
                    break
            if found is None:
                continue
            m = found; ys, xs = np.nonzero(m)
            base = m.copy(); base[int(ys.min()) + 4:] = False
        if pick is None or xs.min() < best:                  # the tail is what reaches furthest back
            best, pick, split = xs.min(), (m, base), found is not None
    if pick is None:
        return None
    m, base = pick
    # distance along the tail from its base: grow from the base inside the tail
    seed = ndimage.binary_dilation(base, iterations=6) & m
    dist = np.full(m.shape, -1, np.int32)
    dist[seed] = 0
    front, d = seed.copy(), 0
    st = np.ones((3, 3), bool)
    while True:
        nxt = ndimage.binary_dilation(front, structure=st) & m & (dist < 0)
        if not nxt.any():
            break
        d += 1
        dist[nxt] = d
        front = nxt
    if d < (12 if split else 30):                             # (of a tail beside a leg only the free end was found)
        return None
    ty, tx = np.unravel_index(int(np.argmax(dist)), dist.shape)          # the tip
    # walk back from the tip through the whole outline behind the hind legs: the thick root of the tail was
    # counted as body above, so it is followed here until the outline widens into the rump
    room = a.copy()
    room[:, int(hind_x):] = False
    g = np.full(a.shape, -1, np.int32)
    g[ty, tx] = 0
    front, d = np.zeros(a.shape, bool), 0
    front[ty, tx] = True
    while True:
        nxt = ndimage.binary_dilation(front, structure=st) & room & (g < 0)
        if not nxt.any():
            break
        d += 1
        g[nxt] = d
        front = nxt
    step, pts, widths = 8, [], []
    for e in range(step, d, step):
        ys, xs = np.nonzero((g > e - step) & (g <= e))
        if not len(xs):
            break
        wd = len(xs) / float(step)
        if len(widths) >= 4 and wd > 2.0 * float(np.median(widths[:8])):
            break                                             # the wave front has spread into the rump
        widths.append(wd)
        pts.append((float(xs.mean()), float(ys.mean())))
    if len(pts) < 4:
        return None
    pts = [(float(tx), float(ty))] + pts
    if root is not None:
        pts.append((float(root[0]), float(root[1])))
    pts = np.asarray(pts[::-1])                               # base first
    seg = np.linalg.norm(np.diff(pts, axis=0), axis=1)
    cum = np.concatenate([[0.0], np.cumsum(seg)])
    ss = np.linspace(0.0, cum[-1], n)
    return [(float(np.interp(q, cum, pts[:, 0])), float(np.interp(q, cum, pts[:, 1]))) for q in ss]


def measure(canon_rgba, labels, ground, canon=None):
    """Returns dict(model=..., geom=..., X=fn, Y=fn, report=[...]).  geom holds the fields of gait.Geom;
    X, Y map a point of the reference canvas (see REF) to this canvas, for walk_rig."""
    alpha = np.asarray(canon_rgba)[..., 3]
    h, w = alpha.shape
    a, cols, top, bot = outline(alpha)
    mod = gait_model(labels)
    # leg roots: over the middle of each pair's stance
    cx = {k: mod["land"][k] - 0.5 * mod["stance"][k] for k in ("fore", "hind")}
    fx, hx = cx["fore"] - 10.0, cx["hind"] + 3.0
    D = fx - hx
    # belly and back between the two pairs, where no leg hangs down in the canon
    x0, x1 = int(hx + 0.25 * D), int(fx - 0.25 * D)
    seg = [x for x in range(x0, x1) if cols[x]]
    belly = float(np.percentile([bot[x] for x in seg], 20))  # legs passing through only make it lower
    top_y = float(np.median([top[x] for x in seg]))
    thick = belly - top_y
    seam = 0.5 * (fx + hx) + 4.0
    geom = dict(
        split_x=float(0.5 * (mod["land"]["hind"] + mod["land"]["fore"] - mod["stance"]["fore"])),
        root=dict(fore=(float(fx), top_y + 0.66 * thick), hind=(float(hx), top_y + 0.58 * thick)),
        seam=float(seam),
        crop=dict(fore=(int(seam - 32), 0, w, h), hind=(0, 0, int(seam + 32), h)),
        belly=(int(seam - 11), int(seam + 32)),
        under=(int(hx + 0.27 * D), int(min(w - 1, fx + 0.12 * D))),
        head_box=(int(fx + 0.10 * D), int(top_y + 0.66 * thick - 8)),
        tail_end=int(hx - 0.25 * D),
        tail_tip=(int(hx - 0.45 * D), 38),
    )
    rx = int(hx - 0.19 * D)
    tail = tail_line(alpha, hx, belly, top_y, ground, root=(rx, top[rx] + 0.1 * thick) if 0 <= rx < w and cols[rx] else None,
                     paws=[p[:2] for p in (labels.get(canon) or {}).get("hind", [])])
    report = []
    geom["hip_y"] = int(top_y + 0.5 * thick)
    geom["tail_hangs"] = False
    if tail is None:
        behind = [top[x] for x in range(0, max(1, int(hx))) if cols[x] and top[x] >= 0]
        raised = bool(behind) and min(behind) < top_y - 0.12 * thick      # carried above the back, curled or a stub
        reach = [x for x in range(0, max(1, geom["tail_end"])) if cols[x] and bot[x] < ground - 12]
        geom["tail_hangs"] = not raised and len(reach) > 0.12 * D
        report.append("no tail line found in the reference drawing: the tail is "
                      + ("shown as in the reference drawing" if raised or geom["tail_hangs"] else "left as drawn") + " and does not sway")
    geom["tail"] = tail
    if not (0.25 * D < thick < 0.9 * D):
        report.append(f"body thickness {thick:.0f}px against leg spacing {D:.0f}px looks odd: check the paw labels")
    mod["lift"] = dict(fore=float(0.31 * (ground - belly)), hind=float(0.28 * (ground - belly)))
    sx = D / (REF["fore_x"] - REF["hind_x"])
    sy = (ground - top_y) / (REF["ground"] - REF["top"])
    X = lambda x: hx + (x - REF["hind_x"]) * sx
    Y = lambda y: top_y + (y - REF["top"]) * sy
    return dict(model=mod, geom=geom, X=X, Y=Y, belly=belly, top=top_y, report=report, scale=(sx, sy))
