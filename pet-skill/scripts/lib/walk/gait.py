"""A walk cycle assembled from a bank of drawn leg poses.

Why: an image model draws good single walking poses but not a consistent gait.  In one 8-frame sheet the
planted paws jump by 125 px between two frames and stand still between the next two, and front and hind
legs are not timed like a cat's walk.  Played back, the feet slide and the walk looks wooden.

What this does instead:
  1. every drawn frame is measured: where are the two front paws and the two hind paws, planted or lifted;
  2. a small gait model says where each paw must be at every moment of a four-beat walk
     (planted paws travel backwards at constant speed, lifted paws swing forward);
  3. for the front pair and the hind pair separately, each drawing gets the moment of the stride it fits best;
  4. an output frame takes, for each pair, the two drawings nearest in time, bends their legs a little so the
     paws sit exactly where the model wants them (pinning), and lets RIFE blend the two;
  5. front half and hind half are joined on one fixed drawing of the upper body (no fur shimmer), and
     walk_rig adds the body motion (shoulders, hips, head, tail).

Front and hind pairs are independent, so the bank does not need a single frame with correct coordination.

Gait time t in [0, 1): near hind lands at 0, near fore at 0.25, far hind at 0.5, far fore at 0.75.
Pair phase psi in [0, 0.5): time since the last landing in that pair (lead leg = the one that landed last).
Full pair phase phi in [0, 1): time since the NEAR leg of the pair landed.  A drawing whose lead leg is the near
one ("F": the far leg swings, behind the near one) has phi = psi; a drawing whose lead leg is the far one
("N": the near leg swings, in front) has phi = psi + 0.5.  The two kinds are not interchangeable: played with
only one kind, the leg that has just swung forward behind the other suddenly is the one in front (the legs
swap sides at every step).  So every drawing needs to be told which of its two paws is the near one.
"""
from __future__ import annotations

import glob
import hashlib
import json
import os
import sys

import numpy as np
from PIL import Image
from scipy import ndimage

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), ".."))
import interp
import paws as pawlib
import tailcut
from plume import Plume
from rig import smoothstep, warp


class Model:
    """A four-beat walk seen from the side, in canvas pixels (the body stays in place, the ground moves back).
    L: stride length = distance the ground travels during one cycle.  Per pair ("fore"/"hind"):
    beta = share of the cycle a paw is on the ground, land = x where it lands, lift = how high it swings.
    The defaults were fitted to the 40 slow-motion drawings (reference canvas, see Geom)."""

    def __init__(self, L=340.0, beta=None, land=None, lift=None):
        self.L = float(L)
        self.beta = dict(fore=0.64, hind=0.54)
        self.land = dict(fore=482.0, hind=236.0)
        self.h = dict(fore=30.0, hind=27.0)
        self.beta.update(beta or {})
        self.land.update(land or {})
        self.h.update(lift or {})

    def leg(self, psi, which):
        """(x, lift) of a paw psi stride-fractions after its landing."""
        psi = float(psi) % 1.0
        land, b, L = self.land[which], self.beta[which], self.L
        if psi < b:
            return land - psi * L, 0.0
        u = (psi - b) / (1 - b)
        x0, m = land - b * L, -L * (1 - b)            # end slopes = ground speed: no skid at lift-off and landing
        x = x0 + (land - x0) * (3 * u * u - 2 * u ** 3) + m * (2 * u ** 3 - 3 * u * u + u)
        lift = self.h[which] * float(smoothstep(u / 0.22) * smoothstep((1 - u) / 0.14))
        return x, lift

    def pair(self, psi, which):
        return self.leg(psi, which), self.leg(psi + 0.5, which)


def fit_pair(model, pw, which, w_stance=0.3, w_lift=1.0):
    """pw: the two paws of a pair as drawn.  Finds the pair phase the drawing fits best.
    The image model draws the swinging leg at a believable moment but often leaves the standing paw where it
    landed, so a planted paw counts less (w_stance) while the other paw is in the air: the standing leg can be
    sheared to where it belongs, a swinging leg cannot be given another pose.
    Returns dict(psi, order, cost, res): order[0] is the index (in pw) of the lead paw."""
    best = None
    both = pw[0]["planted"] and pw[1]["planted"]
    for psi in np.arange(0.0, 0.5, 0.0025):
        A, B = model.pair(psi, which)
        for order in ((0, 1), (1, 0)):
            a, b = pw[order[0]], pw[order[1]]
            wa = 1.0 if (both or not a["planted"]) else w_stance
            wb = 1.0 if (both or not b["planted"]) else w_stance
            ra = (A[0] - a["x"], A[1] - a["lift"])
            rb = (B[0] - b["x"], B[1] - b["lift"])
            c = wa * ra[0] ** 2 + wb * rb[0] ** 2 + w_lift * (ra[1] ** 2 + rb[1] ** 2)
            if best is None or c < best["cost"]:
                best = dict(psi=float(psi), order=order, cost=float(c), res=(ra, rb))
    best["rms"] = float(np.sqrt(best["cost"] / 2))
    return best


def pin_field(shape, legs, y_top, x_root, sigma=24.0, flat=20.0, firm=None):
    """Backward displacement field D that moves each paw by its own amount and leaves the body alone:
    the bent picture is out(q) = in(q - D(q)).
    legs: [(x, y, dx, dy)]: paw position in the drawing and how far it has to move.  A leg is treated as a bar
    from the root (x_root, y_top) to its paw; the bar turns about the root.  D is laid around the bar where it
    ENDS UP: on that line the shift grows linearly from 0 at the root to (dx, dy) at the paw, so every point of
    the old bar lands exactly on the new one, however far the paw travels.  Sideways the shift stays constant
    over the width of the leg (`flat` pixels either side at the paw, narrowing toward the root, and never more
    than the room there is between two legs) and only then fades with sigma: the foot moves as a whole
    instead of being smeared out.
    firm: one flag per leg; where two paws are too close to be moved independently, the firm ones (standing
    paws) are still met exactly and the others take what is left."""
    h, w = shape
    yy, xx = np.mgrid[0:h, 0:w].astype(np.float32)
    n = len(legs)
    ends = [(sx + dx, sy + dy) for (sx, sy, dx, dy) in legs]       # where the paws end up
    room = []
    # a leg that is moved far is moved in its full width: whatever lags behind would be drawn out into a broad stump
    wide = [flat + 0.7 * max(0.0, abs(l[2]) - 15.0) for l in legs]
    for i, (ex, _) in enumerate(ends):
        # (legs that make the same move do not need to be kept apart: they go together, as wide as they are)
        others = [abs(ex - ends[j][0]) for j in range(n)
                  if j != i and np.hypot(legs[j][2] - legs[i][2], legs[j][3] - legs[i][3]) > 6.0]
        room.append(float(np.clip(min(others) / 2.0 - 6.0, 0.0, wide[i])) if others else wide[i])

    def weights(px, py):
        hs, vs = [], []
        for (ex, ey), r in zip(ends, room):
            tau = np.clip((py - y_top) / max(1.0, ey - y_top), 0.0, 1.12)
            xa = x_root + (ex - x_root) * tau
            d = np.maximum(np.abs(px - xa) - r * np.minimum(tau, 1.0) ** min(1.0, flat / max(r, 1.0)), 0.0)
            hs.append(np.exp(-0.5 * (d / sigma) ** 2))
            vs.append(tau)
        return hs, vs

    def denom(hs):
        # near a leg the weights are normalised (two close legs share the shift); far from every leg the
        # denominator tends to 1, so the field dies away instead of dragging the tail or the other pair along
        tot = sum(hs)
        top = hs[0]
        for q in hs[1:]:
            top = np.maximum(top, q)
        return tot + (1.0 - top)

    M = np.zeros((n, n))
    for i, (ex, ey) in enumerate(ends):
        hs, vs = weights(np.float32(ex), np.float32(ey))
        den = denom(hs)
        M[i] = [hs[j] * vs[j] / den for j in range(n)]
    targ = np.array([[l[2], l[3]] for l in legs], np.float64)
    try:
        C = np.linalg.solve(M, targ)
    except np.linalg.LinAlgError:
        C = targ.copy()
    lim = 2.0 * np.abs(targ).max() + 1.0            # paws that overlap cannot be pinned independently
    if np.abs(C).max() > lim:
        C = targ.copy()
        fi = [i for i in range(n) if firm is not None and firm[i]]
        fr = [i for i in range(n) if i not in fi]
        if fi:                                      # ... but a standing paw must not float or slide
            try:
                Cf = np.linalg.solve(M[np.ix_(fi, fi)], targ[fi] - M[np.ix_(fi, fr)] @ C[fr])
                if np.abs(Cf).max() <= 2.0 * lim:
                    C[fi] = Cf
            except np.linalg.LinAlgError:
                pass
    hs, vs = weights(xx, yy)
    den = denom(hs)
    dx = sum(C[i, 0] * hs[i] * vs[i] for i in range(n)) / den
    dy = sum(C[i, 1] * hs[i] * vs[i] for i in range(n)) / den
    # two legs close together are solved for with opposite signs; past the outer one the sum would run on beyond what
    # any paw was asked to do and tip its toes into the ground: nothing moves further than the paws themselves
    dx, dy = (np.clip(d, 1.12 * min(0.0, targ[:, q].min()), 1.12 * max(0.0, targ[:, q].max())) for q, d in enumerate((dx, dy)))
    return dx.astype(np.float32), dy.astype(np.float32)


def paw_drawn_out(field, x, y, half=34, high=20):
    """How far a field pulls a standing paw out of shape: by how many pixels the shift differs from one end of the paw to the other."""
    h, w = field[0].shape
    cut = slice(max(0, int(y) - high), min(h, int(y) + 1)), slice(max(0, int(x) - half), min(w, int(x) + half + 1))
    return max(float(np.ptp(d[cut])) if d[cut].size else 0.0 for d in field)


def paw_squeezed(field, x, y, half=24, above=30, below=6):
    """How much a field squeezes or stretches the picture at the worst place of a lifted paw: 0.3 is three tenths of a pixel per pixel."""
    h, w = field[0].shape
    cut = slice(max(0, int(y) - above), min(h, int(y) + below)), slice(max(0, int(x) - half), min(w, int(x) + half + 1))
    return max(float(np.abs(g).max(initial=0.0)) for d in field for g in np.gradient(d[cut]))


def leg_bent(field, leg, y_top, x_root, half=8):
    """How far a field takes the shank of a standing leg away from the straight turn about its root that was asked for, in pixels."""
    h, w = field[0].shape; x, y, dx, dy = leg; ex, ey = x + dx, y + dy; off = 0.0
    for r in range(int(ey - 0.5 * (ey - y_top)), int(ey) - 12, 4):
        tau = (r - y_top) / max(1.0, ey - y_top); m = x_root + (ex - x_root) * tau
        cut = max(0, min(h - 1, r)), slice(max(0, int(m) - half), min(w, int(m) + half + 1))
        off = max(off, float(np.abs(field[0][cut] - dx * tau).max(initial=0.0)))
    return off


def crossing_field(shape, legs, y_top, x_root, firm, plain, most=9.0, sigma=24.0, flat=20.0):
    """pin_field for a lifted paw that passes right beside or in front of the standing one.  One field cannot give each of two paws that lie a few
    pixels apart its own shift: it is steep between them, and the standing paw, wider than that room, is drawn out into a flat flipper.
    So the two legs first go together, as the standing paw has to go, and then only the lifted one gets the little that is missing.
    Used where the plain field pulls the standing paw apart by more than `most` pixels, this one by half of that at the most, and neither
    the shank above it nor the lifted paw gets more out of shape than it was."""
    if len(legs) != 2 or bool(firm[0]) == bool(firm[1]):
        return plain
    s, f = (legs[0], legs[1]) if firm[0] else (legs[1], legs[0]); foot = s[0] + s[2], s[1] + s[3]
    was = paw_drawn_out(plain, *foot)
    if was <= most or abs(foot[0] - f[0] - f[2]) > 2 * (flat + 12.0):      # further apart each has the room for its own shift
        return plain
    dx, dy = pin_field(shape, [s, (f[0], f[1], s[2], s[3])], y_top, x_root, sigma, flat, firm)
    h, w = shape; yy, xx = np.mgrid[0:h, 0:w].astype(np.float32); ex, ey = f[0] + f[2], f[1] + f[3]
    bar = lambda x, y: np.abs(xx - (x_root + (x - x_root) * np.clip((yy - y_top) / max(1.0, y - y_top), 0.0, 1.0)))
    tau = np.clip((yy - y_top) / max(1.0, ey - y_top), 0.0, 1.0); mine, other = bar(ex, ey), bar(*foot)
    own = np.exp(-0.5 * (np.maximum(mine - flat * tau, 0.0) / sigma) ** 2) * tau
    own *= smoothstep((other - mine + 12.0) / 24.0)                         # what is nearer to the standing leg stays with it
    own *= 1.0 - smoothstep((yy - ey - 2.0) / max(8.0, 0.6 * (foot[1] - ey)))           # below the lifted paw is the standing one
    at = int(np.clip(round(ey), 0, h - 1)), int(np.clip(round(ex), 0, w - 1)); top = max(float(own[at]), 0.5)
    new = tuple((d + own / top * (q - float(d[at]))).astype(np.float32) for d, q in ((dx, f[2]), (dy, f[3])))
    lifted = lambda q: paw_squeezed(q, ex, ey)
    better = (paw_drawn_out(new, *foot) < 0.5 * was and leg_bent(new, s, y_top, x_root) <= max(3.0, leg_bent(plain, s, y_top, x_root))
              and lifted(new) <= max(0.8, lifted(plain)))
    return new if better else plain


TAIL0 = [(113, 100), (100, 135), (80, 160), (52, 180), (12, 193)]     # centre line of the tail (reference canvas)


class Geom:
    """Where things are on the canvas.  All numbers were read off the first walk sheet, whose canvas has the
    middle of the body at x = 267 and the ground at y = 265; another canvas only shifts them."""

    def __init__(self, anchor_x=267, ground=265, size=(502, 271)):
        dx, dy = int(round(anchor_x - 267)), int(round(ground - 265))
        self.dx, self.dy = dx, dy
        self.w, self.h = size
        self.ground = ground
        self.split_x = 232 + dx                                  # hind paws left of it, front paws right
        self.tail_tip = (58 + dx, 38)                            # lobes left of x and higher than this lift: tail tip
        self.seam = 256 + dx                                     # where the hind half and the front half are joined
        self.root = dict(fore=(352.0 + dx, 135.0 + dy), hind=(150.0 + dx, 125.0 + dy))   # top of the leg bars
        self.crop = dict(fore=(224 + dx, 0, self.w, self.h), hind=(0, 0, 288 + dx, self.h))
        self.tail = [(x + dx, y + dy) for x, y in TAIL0]
        self.head_box = (395 + dx, 128 + dy)
        self.belly = (245 + dx, 288 + dx)                         # columns where the belly line is the canon's
        self.under = (205 + dx, 395 + dx)                        # columns where the body's underside can be measured
        self.tail_end = 100 + dx                                 # the free part of the tail lies left of this
        self.body_top = 140 + dy
        self.hip_y = None                                        # measured geometry only: half-way down the trunk
        self.hangs = False                                       # a low tail whose line could not be traced (long fur)

    @classmethod
    def measured(cls, g, ground, size):
        """A Geom from measure.measure()["geom"]: every position read off this pet's own drawings."""
        self = cls(anchor_x=267, ground=ground, size=size)
        self.dx = self.dy = 0
        self.split_x, self.seam, self.tail_end = int(g["split_x"]), int(g["seam"]), int(g["tail_end"])
        self.root = dict(g["root"])
        self.crop = dict(g["crop"])
        self.belly, self.under = tuple(g["belly"]), tuple(g["under"])
        self.head_box, self.tail_tip = tuple(g["head_box"]), tuple(g["tail_tip"])
        self.tail = [tuple(p) for p in g["tail"]] if g.get("tail") else []
        self.hip_y, self.hangs = int(g["hip_y"]), bool(g.get("tail_hangs"))
        return self

    def model(self, **kw):
        m = Model(**kw)
        if "land" not in kw:
            m.land = {k: v + self.dx for k, v in m.land.items()}
        return m


def near_index(pw, spec):
    """Which of the two paws of a pair (front one first) belongs to the near leg.
    spec: "front" / "back" (by position), "air" / "ground" (the lifted / the standing one), or None for the
    rule that holds for hind legs in sheets where the far leg does the swinging: the standing one, and the front
    one while both stand."""
    if spec == "front":
        return 0
    if spec == "back":
        return 1
    planted = [bool(p["planted"]) for p in pw]
    if spec is None:
        return 0 if planted[0] else 1
    if planted[0] == planted[1]:
        raise ValueError("near=%r needs exactly one paw on the ground" % spec)
    air = 1 if planted[0] else 0
    return air if spec == "air" else 1 - air


class Bank:
    """Registered frames + their paws.  `overrides`: {name: {"fore": [[x, y], ...], "hind": [...],
    "near": {"fore": spec, "hind": spec}, "ground": y, "phi": {"fore": 0.66}}} (spec: see near_index; a pair
    without one is not used as a key, except hind pairs, which fall back on the rule.  "ground": where this
    drawing's standing paws touch down when that is not the canvas ground line; only the measured lift depends
    on it.  "phi": full pair phase set by hand instead of fitted)."""

    def __init__(self, frames, geom, overrides=None, names=None):
        self.frames = [np.asarray(f.convert("RGBA")) if isinstance(f, Image.Image) else f for f in frames]
        self.geom = geom
        self.ground, self.split_x = geom.ground, geom.split_x
        ground, split_x = self.ground, self.split_x
        self.h, self.w = self.frames[0].shape[:2]
        self.names = names or [str(i) for i in range(len(self.frames))]
        self.paws = []
        self.near_spec = []
        self.phi_spec = []
        ov = overrides or {}
        for i, f in enumerate(self.frames):
            fore, hind = pawlib.find_paws(f[..., 3], ground, split_x, leg_zone=75, tail=geom.tail_tip)
            o = ov.get(i) or ov.get(str(i)) or ov.get(self.names[i]) or {}
            own = float(o.get("ground", ground))         # this drawing's own ground line: lift is measured from it
            if "fore" in o:
                fore = pawlib.apply_override(fore, o["fore"], own)
            if "hind" in o:
                hind = pawlib.apply_override(hind, o["hind"], own)
            bot = pawlib.bottom_line(f[..., 3])
            for p in fore + hind:                        # a standing paw's height is read off the drawing: a typed-in
                if not p["planted"]:                     # ground line that is a few pixels off leaves the paw floating
                    continue
                x = int(round(p["x"]))
                seen = bot[max(0, x - 10):x + 11]
                if seen.size and seen.max() >= 0 and abs(float(seen.max()) - p["y"]) <= 12:
                    p["y"] = float(seen.max())
            self.paws.append(dict(fore=fore, hind=hind))
            self.near_spec.append(dict(o.get("near") or {}))
            self.phi_spec.append(dict(o.get("phi") or {}))

    def prepare(self, indices=None):
        """Measures the underside of the body and makes two copies of every drawing: one without its front
        legs (for the hind pair) and one without its hind legs (for the front pair).  A drawing bent to a hind
        phase would otherwise carry its own front paw along, at a place where no front paw belongs then."""
        g = self.geom
        idx = list(indices) if indices is not None else list(range(len(self.frames)))
        x0, x1 = g.under
        self.half = {"hind": {}, "fore": {}}
        bots = np.stack([pawlib.bottom_line(self.frames[i][..., 3]) for i in idx])[:, x0:x1]
        bots = np.where(bots < 0, 10 ** 6, bots)
        U = ndimage.median_filter(bots.min(axis=0), size=9, mode="nearest")
        if g.hip_y is not None:
            # a short stretch that hangs lower than what lies on both sides of it is not body: every drawing happens
            # to have a leg or a forearm there
            half = len(U) // 2                           # (the front half only: at the back the thigh borders on the belly)
            U[half:] = ndimage.grey_opening(U, size=61, mode="nearest")[half:]
        self.U = np.full(self.w, self.h, np.int32)      # lowest row of the body itself (belly, chest) per column
        self.U[x0:x1] = U
        if g.hip_y is not None:                         # the front of the chest curves up: from there on it is not underside
            mid = float(np.median(U[: max(1, len(U) // 2)]))
            up = np.nonzero(U < mid - 0.35 * (mid - g.hip_y))[0]
            up = up[up > len(U) // 2]
            if len(up):
                x1 = x0 + int(up[0])
                self.U[x1:] = self.h
                g.under = (x0, x1)
        yy, xx = np.mgrid[0:self.h, 0:self.w]
        zone = yy > (self.U[None, :] + 2)
        zone[:, :x0] = False
        zone[:, x1:] = False
        self.legzone = zone                             # below the body: only legs live here
        for i in idx:
            p = self.paws[i]
            if len(p["hind"]) == 2 and len(p["fore"]) == 2:
                sep = 0.5 * (max(q["x"] for q in p["hind"]) + 22 + min(q["x"] for q in p["fore"]) - 22)
            else:                                        # one pair could not be labelled: split at the seam
                sep = float(g.seam)
            front = self._front_side(i, zone, sep, xx) if g.hip_y is not None else xx > sep
            a = self.frames[i].copy()
            a[zone & front] = 0
            b = self.frames[i].copy()
            b[zone & ~front] = 0
            self.half["hind"][i], self.half["fore"][i] = a, b

    def _front_side(self, i, zone, sep, xx):
        """True where a pixel below the body belongs to the front pair.  A leg goes as a whole with the paw it ends
        in: on tall animals a leg leans well behind its own paw, and a straight cut between the pairs would slice it.
        Only where the two pairs touch each other all the way up is it the straight cut at sep."""
        straight = xx > sep
        p = self.paws[i]
        if len(p["hind"]) != 2 or len(p["fore"]) != 2:
            return straight
        solid = self.frames[i][..., 3] > 24
        yy = np.arange(self.h)[:, None]
        legs_h = self.ground - float(np.median(self.U[self.geom.under[0]:self.geom.under[1]]))
        # the drawing's own belly may hang lower and join the legs, so they are told apart some way down
        for skip in [int(q * legs_h) for q in (0.3, 0.4, 0.2, 0.1)]:
            lab, n = ndimage.label(solid & zone & (yy > self.U[None, :] + skip))
            own = {}
            for w in ("fore", "hind"):
                for q in p[w]:
                    x, y = int(round(q["x"])), int(round(q["y"]))
                    box = lab[max(0, y - 24):y + 3, max(0, x - 10):x + 11]
                    if (box > 0).any():
                        own.setdefault(int(np.bincount(box[box > 0]).argmax()), set()).add(w)
            if any(len(v) > 1 for v in own.values()):
                continue
            fore = [k for k, v in own.items() if v == {"fore"}]
            hind = [k for k, v in own.items() if v == {"hind"}]
            if not fore or not hind:
                continue                                 # (also when a pair stands outside the zone)
            seeds = np.isin(lab, fore + hind)
            j = ndimage.distance_transform_edt(~seeds, return_distances=False, return_indices=True)
            F, H = np.isin(lab, fore), np.isin(lab, hind)
            # in the strip directly under the belly, where the legs still hang together: the straight cut, moved
            # aside where a leg's own top reaches across it
            rows = (yy > self.U[None, :] + skip) & (yy <= self.U[None, :] + skip + 6)
            fx, hx = np.nonzero((F & rows).any(axis=0))[0], np.nonzero((H & rows).any(axis=0))[0]
            cut = sep
            if len(fx):
                cut = min(cut, float(fx.min()) - 3.0)
            if len(hx) and hx.max() < (fx.min() if len(fx) else self.w):
                cut = max(cut, float(hx.max()) + 3.0)
            strip = yy <= self.U[None, :] + skip
            return np.where(strip, xx > cut, F[j[0], j[1]])
        return straight

    def entries(self, model, which, skip=()):
        out = []
        for i, p in enumerate(self.paws):
            pw = p[which]
            if i in skip or len(pw) != 2:
                continue
            spec = self.near_spec[i].get(which)
            if spec is None and which == "fore":
                continue                                 # not told which front leg is the near one
            given = self.phi_spec[i].get(which)
            if given is not None:                        # phase set by hand (the fit follows the standing paw too much)
                ni = near_index(pw, spec)
                side = "F" if (float(given) % 1.0) < 0.5 else "N"
                lead_i = ni if side == "F" else 1 - ni
                psi = float(given) % 0.5
                A, B = model.pair(psi, which)
                a, b = pw[lead_i], pw[1 - lead_i]
                res = ((A[0] - a["x"], A[1] - a["lift"]), (B[0] - b["x"], B[1] - b["lift"]))
                f = dict(psi=psi, order=(lead_i, 1 - lead_i), res=res,
                         rms=float(np.sqrt(sum(v * v for r in res for v in r) / 2)))
            else:
                f = fit_pair(model, pw, which)
                side = "F" if f["order"][0] == near_index(pw, spec) else "N"
            stand = [q["y"] for q in pw if q["planted"]] or [q["y"] for w in ("fore", "hind") for q in p[w] if q["planted"]]
            out.append(dict(i=i, name=self.names[i], which=which, psi=f["psi"], rms=f["rms"], res=f["res"],
                            lead=pw[f["order"][0]], trail=pw[f["order"][1]], side=side, manual=given is not None,
                            own=max(stand) if stand else float(self.ground),     # where this drawing's paws stand
                            phi=(f["psi"] + (0.5 if side == "N" else 0.0)) % 1.0))
        return sorted(out, key=lambda e: e["phi"])


def choose_keys(entries, min_gap=0.035, max_rms=16.0, prefer="", penalty=1.5):
    """Greedy: best-fitting drawings first, none closer than min_gap in phase to one already taken.
    Drawings whose name starts with one of the letters in `prefer` come first at equal fit (their misfit
    counts 1/penalty): consecutive poses from one sheet blend with less fur shimmer."""
    def score(e):
        return e["rms"] / (penalty if (prefer and e["name"][0] in prefer) else 1.0)
    keys = []
    for e in sorted(entries, key=score):
        if e["rms"] > max_rms:
            continue
        if all(min(abs(e["phi"] - k["phi"]), 1.0 - abs(e["phi"] - k["phi"])) >= min_gap for k in keys):
            keys.append(e)
    return sorted(keys, key=lambda e: e["phi"])


def learn_lift(model, keys, sigma=0.035, lo=0.3, hi=1.3):
    """How high the swinging paw is carried, read off the chosen drawings instead of taken from the model.
    The drawings do not agree with one flat height: one sheet carries the hind paw high, the next lets it skim
    forward low, a front paw peels off slowly.  Bending every drawing to one height stretches legs, and where
    the swinging paw is drawn on top of the standing one it cannot be done at all.  So the height asked for at
    a phase is the model's (which gives lift-off and landing) times the ratio drawn / model of the drawings
    around that phase, per pair and per leg (near, far).
    Returns fn(which, leg, own phase of that leg, model lift) -> lift to pin the paw at."""
    table = {}
    for which, ks in keys.items():
        for e in ks:
            q = e["phi"] if e["side"] == "F" else e["phi"] + 0.5              # the lead leg's own phase
            legs = ("near", "far") if e["side"] == "F" else ("far", "near")
            for paw, leg, ph in ((e["lead"], legs[0], q), (e["trail"], legs[1], q + 0.5)):
                tl = model.leg(ph, which)[1]
                if tl <= 0.0 or paw["planted"]:
                    continue
                table.setdefault((which, leg), []).append((ph % 1.0, max(0.0, e["own"] - paw["y"]), tl))

    def fn(which, leg, ph, tl):
        rows = table.get((which, leg))
        if not rows or tl <= 0.0:
            return tl
        num = den = 0.0
        for pk, a, t in rows:
            d = abs((ph - pk + 0.5) % 1.0 - 0.5)
            w = float(np.exp(-0.5 * (d / sigma) ** 2))
            num += w * a
            den += w * t
        if den < 1e-3:
            return tl
        return tl * float(np.clip(num / den, lo, hi))

    fn.table = table
    return fn


# clear, slack, max_swing, min_sep of pin_targets for pets measured one by one: paws this far apart are two separate legs,
# and a paw may swing by close to the standing one (it is drawn in front of or behind it)
LONG_LEGS = (100.0, 12.0, 40.0, 10.0)


def pin_targets(model, e, phase, ground, max_swing=32.0, max_lift=16.0, min_sep=22.0, overlap=30.0, clear=140.0,
                slack=4.0):
    """Where the two paws of drawing e have to go so that it shows pair phase `phase` (lead leg's phase).
    Returns [(x, y, dx, dy, firm)] for lead and trail (firm: a standing paw that goes exactly to its place).
      * a paw that stands (in the model and in the drawing) goes exactly to its place: no sliding;
      * a paw in the air is moved at most max_swing sideways and max_lift up or down: beyond that the leg
        would have to change its pose, which a warp cannot do; the neighbouring drawing has to take over;
      * two legs drawn on top of each other move together, and legs never pass through each other;
      * a swinging paw drawn on or next to the standing one (closer than `clear`) cannot move against it by
        more than a little (`slack` where they overlap): they are one blob in the picture, and what is asked
        of the standing paw comes first.
    The height of a swinging paw is model.pin_lift's when the model has one (see learn_lift)."""
    which = e["which"]
    clear, slack, max_swing, min_sep = getattr(model, "swing_room", (clear, slack, max_swing, min_sep))
    lift_fn = getattr(model, "pin_lift", None)
    legs = ("near", "far") if e["side"] == "F" else ("far", "near")
    rows = []
    for (paw, ph), leg in zip(((e["lead"], phase), (e["trail"], phase + 0.5)), legs):
        tx, tl = model.leg(ph, which)
        up = lift_fn(which, leg, ph % 1.0, tl) if lift_fn is not None else tl
        dx, dy = tx - paw["x"], (ground - up) - paw["y"]
        firm = tl <= 0.0 and paw["planted"]
        if not firm:
            if tl > 0.0:                       # swinging: keep within what a warp can do
                dx = float(np.clip(dx, -max_swing, max_swing))
            reach = max_lift if tl > 0.0 else max(max_lift, getattr(model, "reach_down", 0.0))
            dy = float(np.clip(dy, -max_lift, reach))   # a paw drawn just above the ground when it should land is put down
        rows.append([paw["x"], paw["y"], dx, dy, firm])
    (xl, _, dxl, _, fl), (xt, _, dxt, _, ft) = rows
    gap0 = xt - xl
    if abs(gap0) < overlap:                    # one blob: move as one
        give = (0.3 + 0.5 * abs(gap0) / overlap) * slack if hasattr(model, "swing_room") else 0.0      # (one passes in front of the other: a little it may gain)
        if fl and not ft:
            rows[1][2] = dxl + float(np.clip(dxt - dxl, -give, give))
        elif ft and not fl:
            rows[0][2] = dxt + float(np.clip(dxl - dxt, -give, give))
        elif not fl and not ft:
            rows[0][2] = rows[1][2] = 0.5 * (dxl + dxt)
    else:
        gap = (xt + rows[1][2]) - (xl + rows[0][2])
        sgn = 1.0 if gap0 > 0 else -1.0
        if gap * sgn < min_sep:                # would touch or pass: hold the free paw back
            fix = sgn * min_sep - gap
            if ft and not fl:
                rows[0][2] -= fix
            else:
                rows[1][2] += fix
    if fl != ft:                               # one stands, one swings
        fi, fr = (0, 1) if fl else (1, 0)
        c = float(smoothstep((clear - abs(gap0)) / max(1.0, clear - overlap)))
        room = slack + (1.0 - c) * 60.0
        rx, ry = rows[fr][2] - rows[fi][2], rows[fr][3] - rows[fi][3]
        far = float(np.hypot(rx, ry))
        if far > room:
            rows[fr][2] = rows[fi][2] + rx * room / far
            rows[fr][3] = rows[fi][3] + ry * room / far
    return [tuple(r) for r in rows]


def pinned(bank, model, e, phase, cache=None):
    """Drawing e bent so that its paws are where pin_targets() wants them for pair phase `phase`."""
    key = (e["i"], e["which"], round(phase % 1.0, 5))
    if cache is not None and key in cache:
        return cache[key]
    legs = pin_targets(model, e, phase, bank.ground)
    xr, yt = bank.geom.root[e["which"]]
    dx, dy = pin_field((bank.h, bank.w), [l[:4] for l in legs], yt, xr, firm=[l[4] for l in legs])
    dx, dy = crossing_field((bank.h, bank.w), [l[:4] for l in legs], yt, xr, [l[4] for l in legs], (dx, dy))
    out = warp(bank.half[e["which"]][e["i"]], dx, dy, refine=False)
    if cache is not None:
        cache[key] = out
    return out


def paw_ends(model, e, phase, ground):
    """Where the near and the far paw of drawing e end up when it is bent to lead phase `phase`."""
    lead, trail = pin_targets(model, e, phase, ground)
    a, b = (lead[0] + lead[2], lead[1] + lead[3]), (trail[0] + trail[2], trail[1] + trail[3])
    return dict(near=a, far=b) if e["side"] == "F" else dict(near=b, far=a)


def pair_plan(bank, model, keys, phi, which, max_diff=14.0):
    """What one frame of a pair is made of at full phase phi: (drawing a, its phase, drawing b, its phase, share of b,
    where the near and the far paw end up).  b is None where one drawing is shown alone."""
    n = len(keys)
    told = getattr(model, "cast", {}).get(which)
    if told:                                             # cast_frames has chosen the drawing of every frame
        a = told[int(round(phi * len(told))) % len(told)]
        a, b = a if isinstance(a, tuple) else (a, None)      # two drawings: the picture half way between them
        qa = phi + (0.5 if a["side"] == "N" else 0.0)
        ea = paw_ends(model, a, qa, bank.ground)
        if b is None:
            return a, qa, None, None, 0.0, ea
        qb = phi + (0.5 if b["side"] == "N" else 0.0)
        eb = paw_ends(model, b, qb, bank.ground)
        return a, qa, b, qb, 0.5, {k: tuple(0.5 * u + 0.5 * v for u, v in zip(ea[k], eb[k])) for k in ("near", "far")}
    phis = [k["phi"] for k in keys]
    j = max([i for i in range(n) if phis[i] <= phi + 1e-9], default=-1)
    a = keys[j] if j >= 0 else keys[-1]
    b = keys[(j + 1) % n]
    pa = a["phi"] if j >= 0 else a["phi"] - 1.0
    pb = b["phi"] if j + 1 < n else b["phi"] + 1.0
    s = 0.0 if pb == pa else (phi - pa) / (pb - pa)
    # phase handed to pinned(): that of the drawing's own lead leg (the far leg lands half a stride after the near one)
    qa = phi + (0.5 if a["side"] == "N" else 0.0)
    qb = phi + (0.5 if b["side"] == "N" else 0.0)
    ea, eb = paw_ends(model, a, qa, bank.ground), paw_ends(model, b, qb, bank.ground)
    only_a, only_b = (a, qa, None, None, 0.0, ea), (b, qb, None, None, 0.0, eb)
    if n > 1:
        bend = [max(abs(t[2]) for t in pin_targets(model, k, q, bank.ground)) for k, q in ((a, qa), (b, qb))]
        if max(bend) > 24.0 and min(bend) < 0.6 * max(bend):      # a leg pulled far turns into a stump: show the one bent less
            return only_a if bend[0] < bend[1] else only_b
    if n == 1 or s < 0.04:
        return only_a
    if s > 0.96:
        return only_b
    # RIFE can only blend two pictures of the same pose.  Where the two drawings, both bent to phi, still
    # disagree about where a paw is (a swinging paw is not moved far, crossed legs move as one), a blend tears
    # the leg apart: the nearer drawing is shown alone.
    if max(np.hypot(ea[k][0] - eb[k][0], ea[k][1] - eb[k][1]) for k in ("near", "far")) > max_diff:
        return only_a if s < 0.5 else only_b
    return a, qa, b, qb, s, {k: tuple((1 - s) * u + s * v for u, v in zip(ea[k], eb[k])) for k in ("near", "far")}


def pair_frame(bank, model, keys, phi, which, cache, log=None, max_diff=14.0):
    """One frame of a pair at full phase phi: the two neighbouring keys (on the circle of one whole stride),
    both bent to phi, blended by RIFE."""
    a, qa, b, qb, s, ends = pair_plan(bank, model, keys, phi, which, max_diff)
    cache["ends", which, round(phi, 5)] = ends           # where the paws are in the picture handed back
    wa = pinned(bank, model, a, qa, cache)
    if b is None:
        if bank.geom.hip_y is not None:
            wa = level_bent(bank, wa, which, ends)
        return wa, (a["name"], None, 0.0)
    wb = pinned(bank, model, b, qb, cache)
    box = bank.geom.crop[which]
    ia = Image.fromarray(wa).crop(box)
    ib = Image.fromarray(wb).crop(box)
    mid = interp.between(ia, ib, [round(float(s), 3)])[0]
    out = np.zeros_like(wa)
    out[box[1]:box[3], box[0]:box[2]] = np.asarray(mid)
    return out, (a["name"], b["name"], round(float(s), 3))


def swing_cost(bank, model, keys, which, n_frames=24):
    """How far the swinging paws are from travelling evenly (they must not wait, jump ahead or go back), plus how badly
    the drawings used fit the stride.  Reads positions only, no picture is made."""
    plans = [pair_plan(bank, model, keys, j / n_frames, which) for j in range(n_frames)]
    cost = 0.0
    for leg, off in (("near", 0.0), ("far", 0.5)):
        for j in range(n_frames):
            t0, t1 = (j / n_frames + off) % 1.0, ((j + 1) / n_frames + off) % 1.0
            (m0, l0), (m1, l1) = model.leg(t0, which), model.leg(t1, which)
            if l0 <= 0.0 and l1 <= 0.0:
                continue
            p, q = plans[j][5][leg], plans[(j + 1) % n_frames][5][leg]
            cost += ((q[0] - p[0] - (m1 - m0)) / 10.0) ** 2 + 0.3 * ((q[1] - p[1] + (l1 - l0)) / 10.0) ** 2
    for a, qa, b, qb, s, _ in plans:
        for k, q, part in ((a, qa, 1.0 if b is None else 1 - s), (b, qb, s)):
            if k is None:
                continue                                 # a leg pulled far, or against the other one, gets out of shape
            l, t = pin_targets(model, k, q, bank.ground)
            near = float(np.clip((140.0 - abs(t[0] - l[0])) / 110.0, 0.0, 1.0))
            against = float(np.hypot(t[2] - l[2], t[3] - l[3]))
            cost += part * (max(0.0, max(abs(l[2]), abs(t[2])) - 18.0) / 9.0) ** 2
            cost += part * near * (max(0.0, against - 8.0) / 9.0) ** 2
        if b is not None:                                # a blend of two poses that lie far apart in time is a guess
            cost += 4.0 * s * (1 - s) * (max(0.0, (b["phi"] - a["phi"]) % 1.0 - 0.07) / 0.03) ** 2
        r = a["rms"] if b is None else (1 - s) * a["rms"] + s * b["rms"]
        cost += 0.6 * (r / 10.0) ** 2
    return cost


def even_keys(bank, model, keys, entries, which, max_rms, min_gap=0.02, log=print):
    """Improves a choice of drawings one exchange at a time (add, drop, replace) while that makes the swinging paws
    travel more evenly."""
    pool = [e for e in entries if e["rms"] <= max_rms]
    ident = lambda ks: tuple(sorted((k["name"], k["side"]) for k in ks))
    apart = lambda ks: all(k1["phi"] - k0["phi"] >= min_gap for k0, k1 in zip(ks, ks[1:])) and \
        (len(ks) < 2 or ks[0]["phi"] + 1.0 - ks[-1]["phi"] >= min_gap)
    best, now = swing_cost(bank, model, keys, which), sorted(keys, key=lambda k: k["phi"])
    first = best
    for _ in range(40):
        have = {(k["name"], k["side"]) for k in now}
        tries = [[k for k in now if k is not o] for o in now] if len(now) > 6 else []
        for e in pool:
            if (e["name"], e["side"]) in have:
                continue
            tries.append(now + [e])
            tries += [[k for k in now if k is not o] + [e] for o in now
                      if min(abs(o["phi"] - e["phi"]), 1.0 - abs(o["phi"] - e["phi"])) < 0.13]
        got, seen = None, set()
        for ks in tries:
            ks = sorted(ks, key=lambda k: k["phi"])
            if ident(ks) in seen or not apart(ks):
                continue
            seen.add(ident(ks))
            c = swing_cost(bank, model, ks, which)
            if c < best - 0.05:
                best, got = c, ks
        if got is None:
            break
        now = got
    log("even swing", which, "%.1f -> %.1f" % (first, best), [k["name"] for k in now])
    return now


def cast_frames(bank, model, entries, which, max_rms, n_frames=24, fixed=None, extra=None):
    """Chooses the drawing of every frame of a pair in one go: the round trip through n_frames drawings with the least
    total cost.  A drawing costs what has to be done to it (legs bent far, legs pushed against each other, a standing paw
    that does not reach its place, a poor fit); a step from one frame to the next costs what the swinging paws stray from
    an even pace.  Order in time is kept.  fixed: {frame: name} already decided.  extra: {name: cost} of what
    else speaks against a drawing (dull_paws).  Returns the list of drawings, one per frame, and the total cost."""
    pool = [e for e in entries if e["rms"] <= max_rms]
    if not pool:
        raise SystemExit(f"{which} legs: none of the {len(entries)} labelled drawings fits the walk within {max_rms:g} px: "
                         "the eight grids of a full stride are needed, with the paws marked on the right legs (references/walk.md)")
    n, m = n_frames, len(pool)
    node, ends = np.zeros((n, m)), np.zeros((n, m, 4))
    for j in range(n):
        phi = j / n
        want = [model.leg((phi + off) % 1.0, which) for off in (0.0, 0.5)]
        for i, e in enumerate(pool):
            away = abs((e["phi"] - phi + 0.5) % 1.0 - 0.5)
            if away > 0.12:
                node[j, i] = 1e6; continue
            q = phi + (0.5 if e["side"] == "N" else 0.0)
            l, t = pin_targets(model, e, q, bank.ground)
            at = paw_ends(model, e, q, bank.ground)
            ends[j, i] = at["near"][0], at["near"][1], at["far"][0], at["far"][1]
            near = float(np.clip((140.0 - abs(t[0] - l[0])) / 110.0, 0.0, 1.0))
            c = (max(0.0, max(abs(l[2]), abs(t[2])) - 16.0) / 8.0) ** 2
            c += near * (max(0.0, float(np.hypot(t[2] - l[2], t[3] - l[3])) - 6.0) / 7.0) ** 2
            for leg, (x, up) in zip(("near", "far"), want):
                if up <= 0.0:                            # it stands: any miss is seen as sliding or floating
                    c += ((at[leg][0] - x) / 4.0) ** 2 + ((at[leg][1] - bank.ground) / 4.0) ** 2
            node[j, i] = c + 0.5 * (e["rms"] / 10.0) ** 2 + (away / 0.06) ** 2 + (extra or {}).get(e["name"], 0.0)
    by = {e["name"]: i for i, e in enumerate(pool)}
    for j, name in (fixed or {}).items():                # "E4", or "E4+E5" for the picture half way between two drawings
        i, k = by[name.split("+")[0]], by[name.split("+")[-1]]
        ends[j, i] = 0.5 * (ends[j, i] + ends[j, k])
        node[j] += 1e7; node[j, i] = min(node[j, i], 1e6) - 1e6
    phis = np.array([e["phi"] for e in pool])
    fore = (phis[None, :] - phis[:, None] + 0.5) % 1.0 - 0.5
    order = np.where(fore < -0.015, 1e5, np.where(fore < 0, 1.0, 0.0))       # never back in time

    def step(j):
        c = order.copy(); k = (j + 1) % n
        for col, off in ((0, 0.0), (2, 0.5)):
            (m0, l0), (m1, l1) = model.leg((j / n + off) % 1.0, which), model.leg((k / n + off) % 1.0, which)
            if l0 > 0.0 or l1 > 0.0:
                dx = ends[k][None, :, col] - ends[j][:, None, col] - (m1 - m0)
                dy = ends[k][None, :, col + 1] - ends[j][:, None, col + 1] + (l1 - l0)
                c += (dx / 8.0) ** 2 + 0.3 * (dy / 8.0) ** 2
        return c
    # least cost from every first drawing to every last one, then closed to a ring
    best, back = np.full((m, m), 1e9), []
    best[np.arange(m), np.arange(m)] = node[0]
    for j in range(n - 1):
        total = best[:, :, None] + step(j)[None]
        back.append(total.argmin(axis=1)); best = total.min(axis=1) + node[j + 1][None]
    ring = best + step(n - 1).T
    first, last = np.unravel_index(int(ring.argmin()), ring.shape)
    way = [int(last)]
    for b in reversed(back):
        way.append(int(b[first, way[-1]]))
    out = [pool[i] for i in reversed(way)]
    for j, name in (fixed or {}).items():
        if "+" in name:
            out[j] = tuple(pool[by[q]] for q in name.split("+"))
    return out, float(ring.min() + 1e6 * len(fixed or {}))


def tube(shape, line, radius):
    h, w = shape
    yy, xx = np.mgrid[0:h, 0:w].astype(np.float32)
    pts = np.asarray(line, np.float32)
    best = np.full((h, w), 1e9, np.float32)
    for (x0, y0), (x1, y1) in zip(pts[:-1], pts[1:]):
        vx, vy = x1 - x0, y1 - y0
        t = np.clip(((xx - x0) * vx + (yy - y0) * vy) / (vx * vx + vy * vy), 0, 1)
        best = np.minimum(best, np.hypot(xx - (x0 + t * vx), yy - (y0 + t * vy)))
    return best < radius


def drop_tail(rgba, line, drop, x_full, x_zero, radius=27.0, fade=14.0):
    """The canonical tail hung a little lower: by `drop` pixels up to column x_full, tapering to nothing at
    x_zero (the base).  The drawings' own tails hang at slightly different heights; with the canonical one
    lowest, none of them shows below it.  Returns the picture and the shifted tail line."""
    h, w = rgba.shape[:2]
    yy, xx = np.mgrid[0:h, 0:w].astype(np.float32)

    def amount(x):
        return drop * np.clip((x_zero - x) / float(x_zero - x_full), 0.0, 1.0)
    inside = tube((h, w), line, radius)
    dist = ndimage.distance_transform_edt(~inside)
    dy = (amount(xx) * smoothstep(1.0 - dist / fade)).astype(np.float32)
    out = warp(rgba, np.zeros_like(dy), dy)
    return out, [(float(x), float(y + amount(x))) for x, y in line]


def _leg_trace(solid, paws):
    """The legs above the given paws: row by row upwards, as long as the run of pixels stays about as wide as a leg."""
    out = np.zeros_like(solid); w = solid.shape[1]
    for p in paws:
        y, c, usual = int(round(p["y"])) - 2, int(round(p["x"])), []
        while y > 0:
            row = solid[y]
            near = np.nonzero(row[max(0, c - 14):c + 15])[0]
            if not len(near):
                break
            i = max(0, c - 14) + int(near[np.argmin(np.abs(near + max(0, c - 14) - c))]); a = b = i
            while a > 0 and row[a - 1]:
                a -= 1
            while b < w - 1 and row[b + 1]:
                b += 1
            if len(usual) >= 12 and b - a + 1 > 1.8 * float(np.median(usual)):
                break
            usual.append(b - a + 1); out[y, a:b + 1] = True; c = (a + b) // 2; y -= 1
    return ndimage.binary_dilation(out, iterations=2)


def lock_mask(bank, canon, frames, erode=8, band=12, tail_radius=19, tail_from=0.15, feather=2.0, tail_zone=16.0, canon_paws=(), plume=None, log=lambda *x: None):
    """Where the canonical drawing is shown instead of the frame's own.  Returns (z, T, zone):
    z    weight of the canonical drawing (float, feathered);
    T    silhouette of the canonical tail;
    zone ring beside the canonical tail in which leftovers of a frame's own tail are removed.
    Canonical: the body core shared by all drawings, a band along the whole top outline (back, neck, head,
    ears, tail) with nothing of a frame above it, the head, the belly line between the legs, and the tail."""
    g = bank.geom
    al = np.stack([f[..., 3] > 128 for f in frames])
    core = ndimage.binary_erosion(al.all(axis=0), iterations=erode)
    ca = canon[..., 3] > 128
    h, w = ca.shape
    yy, xx = np.mgrid[0:h, 0:w]
    has = ca.any(axis=0)
    top = np.where(has, np.argmax(ca, axis=0), h)
    if g.hip_y is not None:                              # further down than this the thigh turns with every step
        core &= ~((yy > g.hip_y + 0.3 * (g.ground - g.hip_y)) & (xx < g.seam))
    z = core.copy()
    # ... in every column whose top is body or tail (further right the topmost thing is a fore paw)
    if g.hip_y is None:
        z |= (yy <= top[None, :] + band) & (has & ((top < g.ground - 60) | (np.arange(w) < g.tail_end)))[None, :]
        z[:, :int(np.argmax(has))] = True               # left of the tail tip there is nothing
    else:
        # a column whose topmost thing lies below the middle of the trunk shows a leg stretched forward or back
        # there: locking it would cut the other drawings' legs off along a vertical line
        z |= (yy <= top[None, :] + band) & (has & (top < g.hip_y))[None, :]
        first = np.where(core.any(axis=0), np.argmax(core, axis=0), 0)      # and no gap between that band and the core, which
        z |= ca & (yy <= first[None, :]) & (has & (top < g.hip_y) & (first < g.hip_y))[None, :]     # one drawing with a lower back would open
        z[:g.hip_y, :int(g.root["hind"][0])] = True     # rump and a raised, short or curled tail: no leg gets up there
    z[:g.head_box[1], g.head_box[0]:] = True
    x0, x1 = g.belly
    z |= (xx >= x0) & (xx < x1) & (yy >= top[None, :]) & (yy <= bank.U[None, :] + 2)
    T = np.zeros((h, w), bool)
    zone = np.zeros((h, w), bool); outer = np.zeros((h, w), bool)
    if g.tail and plume is not None:
        pass                                             # laid over the finished frame (plume.py)
    elif g.tail:
        pts = np.asarray(g.tail, np.float32)
        seg = np.linalg.norm(np.diff(pts, axis=0), axis=1)
        cum = np.concatenate([[0], np.cumsum(seg)])
        ss = np.linspace(tail_from * cum[-1], cum[-1], 40)
        line = np.stack([np.interp(ss, cum, pts[:, 0]), np.interp(ss, cum, pts[:, 1])], axis=1)
        T = tube((h, w), line, tail_radius) & ca
        if g.hip_y is not None:                          # a tail thicker than the tube: its outer fur belongs to it too
            for y in np.nonzero(T.any(axis=1))[0]:
                e, b = int(np.argmax(ca[y])), int(np.argmax(T[y]))
                if 0 < b - e <= tail_radius + 6 and ca[y, e:b].all():
                    T[y, e:b] = True
            # a tip that curls up is not on the measured line: further back than the line ends there is nothing but tail
            tip = ca & (xx <= pts[-1, 0]) & (np.abs(yy - pts[-1, 1]) < 3 * tail_radius) & (yy < g.ground - 0.1 * (g.ground - g.hip_y))
            lab, _ = ndimage.label(T | tip); T = np.isin(lab, np.unique(lab[T & (lab > 0)]))
            for y in np.nonzero(T.any(axis=1))[0]:       # ... nor is the edge of the thigh, across the gap from it, in the first rows
                x = np.nonzero(T[y])[0]; cut = np.nonzero(np.diff(x) > 1)[0]
                if len(cut) and y > g.hip_y:
                    T[y, x[cut[0]] + 1:] = False
        z |= T
        if g.hip_y is not None:
            first = int(np.argmax(has))
            if T[:, first:first + 4].any():              # the tail tip is what reaches furthest back:
                z[:, :first] = True                      # nothing beyond it, and along its upper edge only the
                of_tail = has & T[np.minimum(top + 2, h - 1), np.arange(w)] & (np.arange(w) < g.tail_end)      # reference tail
                of_tail |= (np.arange(w) >= first) & (np.arange(w) < first + 6)      # (the rounded end of the tip is only a few pixels high)
                z |= (yy <= top[None, :] + band) & of_tail[None, :]
                outer = ((xx < first) | (yy <= top[None, :] + 1) & of_tail[None, :]) & (yy < np.nonzero(T.any(axis=1))[0].max())     # beside the tail, away from the legs
        zone = (ndimage.distance_transform_edt(~T) <= tail_zone) & ~T & (xx < g.tail_end) & (yy > top[None, :])
    elif g.hangs:
        # a feathered tail merges with the thighs, so there is no line to follow.  But the tail is in the same place
        # in every drawing and the legs are not: what most drawings cover behind the rump is tail
        occ = np.mean([f[..., 3] > 128 for f in bank.frames], axis=0)
        T = ca & (occ >= 0.5) & (xx < g.tail_end + 6) & (yy >= g.hip_y)
        T = ndimage.binary_dilation(T, iterations=10) & ca & (occ >= 0.25) & (xx < g.tail_end + 6)
        T &= ~(_leg_trace(ca, canon_paws) & (occ < 0.75))    # the reference drawing's own hind leg is not tail
        z |= T
        zone = (ndimage.distance_transform_edt(~T) <= 24) & ~T & (xx < g.tail_end) & (yy >= g.hip_y)
    if g.hip_y is not None:                              # a spot of a frame's own, half under the edge of the core, leaves
        marks = np.zeros((h, w), bool)                   # specks beside the reference's spot: cover the whole of it
        for f in frames:
            on = f[..., 3] > 200
            lum = f[..., :3].mean(axis=2).astype(np.float32)
            wt = ndimage.gaussian_filter(on.astype(np.float32), 9.0) + 1e-3
            marks |= on & (ndimage.gaussian_filter(np.where(on, lum, 0), 9.0) / wt - ndimage.gaussian_filter(lum, 1.0) > 18.0)
        marks = ndimage.binary_dilation(marks, iterations=4) & ndimage.binary_erosion(ca, iterations=3)
        belly = marks & (yy <= bank.U[None, :] + 3) & (xx >= g.under[0] - 10) & (xx < g.seam)      # ... also where it sits low on the flank
        z |= marks & (ndimage.distance_transform_edt(~core) <= 16) & ((yy < g.hip_y + 0.12 * (g.ground - g.hip_y)) & (xx < g.under[0]) | belly)
    z = ndimage.gaussian_filter(z.astype(np.float32), feather)
    if g.hip_y is not None:                              # ... and it takes over little by little: no line across the thigh
        leg = g.ground - g.hip_y
        lums = [(f[..., 3] > 128, ndimage.gaussian_filter(f[..., :3].mean(axis=2).astype(np.float32), 3.0)) for f in [canon] + list(frames)]

        def marked(y0, y1):                              # spots or stripes there, in any drawing, would be seen double in a slow change
            band = (yy >= y0) & (yy < y1) & (xx < g.under[0]) & (xx > g.root["hind"][0] - 0.4 * leg)
            on = [lum[band & on_] for on_, lum in lums]
            return max([float(np.percentile(v, 90) - np.percentile(v, 1)) for v in on if v.size > 50] or [0.0])
        end = g.hip_y + 0.30 * leg
        wide = max([q * leg for q in (0.1, 0.16, 0.22, 0.28, 0.36) if marked(end - q * leg, end) < 55.0] or [0.06 * leg])
        log("thigh fade", round(end - wide), round(end), "marked", [round(marked(end - q * leg, end)) for q in (0.06, 0.1, 0.16, 0.22, 0.28)])
        down = smoothstep((yy - end + wide) / wide) * np.clip((g.under[0] + 5.0 - xx) / 25.0, 0, 1)
        z = np.where(T | outer | belly, z, z * (1.0 - down)).astype(np.float32)
        bank.band = (end - wide, end)
    return z, T, zone, top, feather


_DISC4 = np.hypot(*np.mgrid[-4:5, -4:5]) <= 4.3


def own_tail(solid, T, hip_y, tail_end, wide=52, late=18, paws=()):
    """What is left of a frame's own tail on the inner side of the reference tail T: seen from below, row by row, a strip that lies beside
    T within `late` rows of its lower end is tail; one that goes on free, or comes from further down, is a leg.  Further up, where leg and
    tail are one, the edge runs back to T little by little.  paws: where the hind paws are in this frame; a strip with a paw at its end is a
    leg, also when the paw is lifted beside a tail that hangs lower than it."""
    h, w = solid.shape; out = np.zeros_like(solid); rows = np.nonzero(T.any(axis=1))[0]; body = solid & ~T
    start = min(h - 1, rows.max() + late - 4)
    below = [(np.nonzero(body[start])[0], "leg", [])] if body[start].any() else []
    for y in range(start - 1, max(hip_y, rows.min()) - 1, -1):
        edge = int(np.nonzero(T[y])[0].max()) if T[y].any() else -9
        lab, n = ndimage.label(body[y]); now = []
        for k in range(1, n + 1):
            r = np.nonzero(lab == k)[0]
            under = [b for b in below if len(np.intersect1d(np.arange(r[0] - 1, r[-1] + 2), b[0]))]
            kinds = {b[1] for b in under}; seen = [q for b in under for q in b[2]] + [(y, r)]
            beside = 0 <= edge and r[0] - edge <= 3 and r[-1] > edge
            if not kinds & {"leg", "tail"} and any(0 <= py - 6 - y < late and r[0] - 3 <= px <= r[-1] + 3 for px, py in paws):
                kinds.add("leg"); seen = [(y, r)]
            if "leg" in kinds or r[0] > tail_end + wide:
                g = max([b[0].max() for b in under if b[1] == "tail"] or [-1])      # what was tail a row further down is still on it
                if beside and g - r[0] > 2:
                    cut = r[r < g - 1]; out[y, cut] = True; now.append((cut, "tail", []))
                    r = r[r >= g - 1]
                now.append((r, "leg", []))
            elif "tail" in kinds or beside and len(r) <= wide:
                for q, x in seen:
                    out[q, x] = True
                now.append((r, "tail", []))
            else:
                now.append((r, "leg" if len(seen) > late else "new", seen))
        below = now
    return out


def own_front(own, T, free):
    """Where a frame's own tail ends in front, row by row: {row: (that column, does it hang free there?)}, also where it lies on a leg and the
    outline cannot part the two.  Its back edge is always free, and how wide it is shows in the rows in which it hangs free itself.  Empty unless
    enough of them do.  free: the row in which the reference tail T has left the rump; above it T is no measure."""
    h, w = own.shape; at = np.nonzero(T.any(axis=1))[0]; rows = []
    if free is None or not len(at):
        return {}
    half = 0.4 * float(np.median(T[at].sum(axis=1)))
    for y in at[at >= free]:
        b = int(np.argmax(own[y])); r = int(np.argmin(own[y, b:])) if not own[y, b:].all() else w
        if not own[y].any() or rows and (b - rows[-1][1] > half or b >= rows[-1][1] + rows[-1][2]):
            break                                        # its tip is higher up than T's: below it the hindmost thing is a leg
        rows.append((int(y), b, r))
    if len(rows) < 30:
        return {}
    rows, back, run = np.array(rows).T; wide = T[rows].sum(axis=1); seen = abs(run / wide - 1) < 0.25
    for k in range(1, len(seen)):                        # ... and so does the tip, where it gets narrower row by row
        seen[k] |= seen[k - 1] and run[k] <= run[k - 1] + 2
    if seen.sum() < max(12, 0.12 * len(rows)):
        return {}
    ends = ndimage.median_filter(back, 9) + np.interp(rows, rows[seen], ndimage.median_filter(run[seen].astype(float), 5))
    return {int(y): (float(min(e, np.nonzero(T[y])[0][-1] + 0.75 * n)), bool(q)) for y, e, n, q in zip(rows, ends, wide, seen)}


def _hair(T, share=0.1):
    return max(2.0, share * float(np.median(T.sum(axis=1)[T.any(axis=1)]))) if T.any() else 2.0


def leg_behind(low, T, front, least, hair=0.1, opens=0.5):
    """A frame's own tail (front: own_front) goes where it stands out in front of the reference tail T.  The leg it lay on goes on up to T, with its
    own fur mirrored, and then parts from it little by little: down to where its own edge comes out from behind the tail, or `opens` pixels a row
    where that is not seen; it stays at least `least` thick.  low: premultiplied.
    hair: how far the tail's soft and often lighter rim stands out beyond that, as a share of its width.
    Returns the gap between the two."""
    h, w = T.shape; open_ = np.zeros_like(T); at = np.nonzero(T.any(axis=1))[0]; hair = _hair(T, hair); edge = {int(y): int(np.nonzero(T[y])[0][-1]) + 1 for y in at}
    rows = [y for y in sorted(front) if front[y][0] + hair > edge[y]]
    if not rows:
        return open_
    body = (low[..., 3] > 128) & ~T; start = np.array([front[y][0] + hair for y in rows]); legs = {}

    def leg(y, x, free=False):                           # (first column, end) of what goes on beside a tail that ends in x
        c = s = min(w - 1, int(np.ceil(x)))
        while s < w and body[y, s] and not free:         # ... that is, a leg it touches: beside a tail that hangs free there is nothing to mend
            s += 1
        return c, s

    def beside(y):                                       # where the leg's own edge is seen in row y, with background between it and T
        x = np.nonzero(low[y, edge.get(y, 0):, 3] > 128)[0] if y < h else ()
        return float(x[0] + edge.get(y, 0)) if len(x) and (y not in edge or low[y, edge[y] + 1:edge[y] + 4, 3].min() <= 128) else None

    def mirror(y, c, s, x):                              # the leg begins in column x: its own fur from c on, mirrored before that
        a = edge[y]; q = np.arange(a, c); low[y, q] = low[y, np.minimum(2 * c - q, max(c, s - 2))]
        x = max(float(a), x); i = int(x); low[y, a:i] = 0; open_[y, a:i + 1] = x > a
        if i < w:
            low[y, i] *= 1.0 - (x - i)
    for k, y in enumerate(rows):
        c, s = leg(y, start[k], front[y][1])
        if s - c >= 4:
            legs[y] = (c, s); start[k] = min(start[k], s - least)
        else:                                            # no leg there: the tail goes, with its soft rim
            c = int(front[y][0]) + 1; low[y, edge[y]:c] = 0; k = c
            while k < min(c + 3, w) and low[y, k, 3] < 200:
                low[y, k] = 0; k += 1
    start = dict(zip(rows, ndimage.gaussian_filter1d(ndimage.minimum_filter1d(start, 7), 3.0))); ys = sorted(legs)
    for y0, y1 in ((int(r[0]), int(r[-1])) for r in np.split(np.array(ys), np.nonzero(np.diff(ys) > 1)[0] + 1) if len(r)):
        top, end = beside(y0 - 1), beside(y1 + 1) if y1 + 1 in front or y1 + 1 > at[-1] else None; x0 = edge[y0] if top is None else top
        for k, y in enumerate(range(y0, y1 + 1)):
            x = x0 + (end - x0) * (k + 1.0) / (y1 - y0 + 2.0) if end is not None else edge[y] + opens * k if top is None else start[y]
            mirror(y, *legs[y], min(x, start[y]))
        d = legs[y0][0] - edge[y0]
        for y in range(y0 - 1, y0 - int(2 * d), -1) if top is None else ():      # above that the tail does not end all at once: it narrows down to T
            c, s = leg(y, edge[y] + d - 0.5 * (y0 - y)) if y in edge else (0, 0)
            if s - c < 4:
                break
            mirror(y, c, s, 0.0)
    return open_


def spare_legs(off, front, hair):
    """A leg that goes on behind the tail and comes out below it ends beside the tail too, as what is left of a frame's own tail does (off: own_tail).
    But it is seen further forward than that tail reaches (front: own_front), and so is what it hangs from."""
    out = off.copy(); below = []
    for y in range(off.shape[0] - 2, -1, -1):
        now = []
        if off[y].any():
            lab, n = ndimage.label(off[y])
            for r in (np.nonzero(lab == k)[0] for k in range(1, n + 1)):
                if r[-1] > front[y][0] + hair + 4 if y in front else any(r[0] <= b[-1] and r[-1] >= b[0] for b in below):
                    out[y, r] = False; now.append(r)
        below = now
    return out


def crotch_gap(T, clear, free):
    """The gap between the hanging tail and the thigh in the reference drawing (clear: where it shows nothing), row by row from the row `free`,
    in which it is open, up to its top and down as far as the tail goes."""
    h, w = T.shape; out = np.zeros_like(T)
    for y, step in ((free, -1), (free + 1, 1)):
        while 0 <= y < h and T[y].any():
            e = int(np.nonzero(T[y])[0][-1]) + 1; c = np.nonzero(clear[y, e:e + 4])[0]
            if not len(c):
                break
            a = e + int(c[0]); out[y, a:a + (int(np.argmin(clear[y, a:])) if not clear[y, a:].all() else w - a)] = True; y += step
    return out


def round_crotch(off, T, clear, free, most=16):
    """own_tail ends in the row where a frame's own tail and thigh grow together: a gap cut off straight.  From there up it narrows as the
    reference drawing's does, whose tail is the one that is shown."""
    out = np.zeros_like(off); rows = np.nonzero(off.any(axis=1))[0]
    if free is None or not len(rows) or not free - most <= rows[0] <= free + most:
        return out
    y1 = int(rows[0]); gap = crotch_gap(T, clear, free); above = np.nonzero(gap[:y1].any(axis=1))[0]
    if not len(above) or not gap[y1].any():
        return out
    y0 = int(above[0]); d = int(np.nonzero(off[y1:y1 + 3].any(axis=0))[0][-1]) - int(np.nonzero(gap[y1])[0][-1])
    for y in range(y0, y1):
        x = np.nonzero(gap[y])[0]
        if len(x):                                       # ... moved over little by little to where this frame's own thigh begins
            out[y, x[0]:max(x[0], int(round(x[-1] + d * (y - y0 + 1.0) / (y1 - y0 + 1.0)))) + 1] = True
    return out


def no_tooth(img, T, free, r):
    """Where the gap beside the reference tail and the gap in front of a frame's own tail do not reach up equally far, a tooth of fur
    hangs between the two: what is narrower than 2r goes."""
    h, w = T.shape; x = int(np.nonzero(T[free])[0][-1]); r = max(3, int(round(r))); deep = 3 * r; m = 3 * r
    a, b, c, d = max(0, free - deep - m), min(h, free + deep + m), max(0, x - 2 * m), min(w, x + 7 * r + m); on = img[a:b, c:d, 3] > 128
    disc = np.hypot(*np.mgrid[-r:r + 1, -r:r + 1]) <= r + 0.3; tooth = on & ~ndimage.binary_opening(on, structure=disc) & ~T[a:b, c:d]
    tooth[:m] = False; tooth[-m:] = False; tooth[:, :x - c] = False; tooth[:, -m:] = False
    lab, n = ndimage.label(tooth); gone = np.zeros_like(tooth)
    for k in range(1, n + 1):
        ys, xs = np.nonzero(lab == k); y = int(ys.max())      # nothing below it, a gap on either side
        if len(ys) > 6 and not on[y + 1, xs[ys == y]].any() and not on[y, xs.min() - 2] and not on[y, min(xs.max() + 2, on.shape[1] - 1)]:
            gone |= lab == k
    if not gone.any():
        return img
    out = img.copy(); part = out[a:b, c:d]; part[ndimage.binary_dilation(gone, iterations=2) & ~T[a:b, c:d] & (gone | (part[..., 3] < 250))] = 0
    fade = np.zeros((h, w), np.float32); fade[a:b, c:d] = np.clip(ndimage.gaussian_filter(ndimage.binary_dilation(gone, iterations=6).astype(np.float32), 2.0), 0, 1); fade[T] = 0
    return _round(out, fade, 3.2, 3.6)


def compose(bank, hind, fore, canon, lock, seam=None, half=8, haze=3.0, belly_run=12, fillet=18.0, crotch=48, paws=()):
    """Hind picture on the left, front picture on the right, legs of both below the body, the canonical
    drawing where the lock says so.  All blending is premultiplied."""
    z, T, tzone, top, feather = lock
    g = bank.geom
    if g.hip_y is not None:                              # deep-chested animals: their bellies differ by more pixels
        u = np.median(bank.U[g.under[0]:g.under[1]])         # (... and long fur hangs lower in one drawing than in the next)
        belly_run = max(belly_run, int(0.2 * (u - g.hip_y)), int(0.2 * (bank.ground - u)))
    seam = g.seam if seam is None else seam
    h, w = canon.shape[:2]
    xs = np.arange(w, dtype=np.float32)
    a = smoothstep((xs - (seam - half)) / (2.0 * half))[None, :, None]

    def pm(x):
        f = x.astype(np.float32)
        f[..., :3] *= f[..., 3:4] / 255.0
        return f
    if g.hip_y is not None:
        hind = meet_rump(hind, canon, g, T)
        fore = meet_chest(fore, canon, g)
        fore = meet_belly(fore, hind, g, seam)
    H, F = pm(hind), pm(fore)
    low = H * (1 - a) + F * a
    # below the body both pairs keep all of their legs: a seam there would cut a paw that reaches across it
    c0, c1 = g.crop["fore"][0], g.crop["hind"][2]
    zone = bank.legzone.copy()
    zone[:, :c0] = False
    zone[:, c1:] = False
    over = F + H * (1 - F[..., 3:4] / 255.0)
    low = np.where(zone[..., None], over, low)
    # the in-between pictures leave a faint veil where a leg has moved away: only what touches something solid stays
    # (a veil is up to two thirds opaque, so "solid" is set high; the soft edge of a solid shape is kept)
    far = ndimage.distance_transform_edt(low[..., 3] < 200)
    low *= np.clip((haze - far) / 1.5, 0.0, 1.0)[..., None]
    solid = low[..., 3] > 128
    # the underside of the body: wherever no leg hangs from it, the canonical underside is shown (down to the
    # line U) and the few rows of the frame's own belly below that line go.  The stretch between the legs
    # changes from frame to frame, so this is decided per column.  Next to a leg the frame keeps the rounded
    # corner where the leg runs into the belly: up to belly_run rows at the leg, none `fillet` columns away.
    u0, u1 = g.under
    runs = np.zeros(w, int)
    for x in range(u0, u1):
        y0 = int(bank.U[x]) + 3
        col = solid[y0:y0 + belly_run + 2, x]
        runs[x] = int(np.argmin(col)) if not col.all() else belly_run + 2
    leg = np.zeros(w, bool)
    leg[u0:u1] = runs[u0:u1] > belly_run
    # a drawing whose whole body hangs lower than the canonical one: the flat strip that goes on from the middle of the belly is still
    # belly, however deep it is, not the beginning of a leg (it would show as a block under the chest, in this frame only)
    far = int(1.6 * belly_run); long = runs.copy()
    for x in np.nonzero(leg[u0:u1])[0] + u0:
        col = solid[int(bank.U[x]) + 3:int(bank.U[x]) + 3 + far + 2, x]
        long[x] = int(np.argmin(col)) if not col.all() else far + 2
    level = np.zeros(w, bool)
    level[u0 + 8:u1 - 8] = (abs(long[u0 + 16:u1] - long[u0:u1 - 16]) <= 6) & (long[u0 + 8:u1 - 8] <= far)      # a leg gets deeper far quicker than this
    lab, n = ndimage.label(level)
    for k in range(1, n + 1):
        xs = np.nonzero(lab == k)[0]
        if len(xs) >= 32:
            for step in (-1, 1):                         # ... up to the step at its end, which the slope above cannot see
                e = x = int(xs[0] if step < 0 else xs[-1])
                while abs(x + step - e) <= 9 and u0 <= x + step < u1 and abs(long[x + step] - long[e]) <= 4 and long[x + step] <= far:
                    x += step
                xs = np.union1d(xs, np.arange(min(e, x), max(e, x) + 1))
            xs = xs[leg[xs]]; runs[xs] = long[xs]; leg[xs] = False
    leg = ndimage.binary_closing(leg, structure=np.ones(5, bool))
    leg[:u0] = True
    leg[u1:] = True
    leg = ndimage.binary_opening(leg, structure=np.ones(7, bool))      # a leg is never a few pixels wide: that is a stray strip
    # a short stretch between two legs is where the two legs of one pair run together, not belly: it keeps the
    # frame's own outline (cutting it to the canonical underside leaves a notch between the legs)
    lab, nlab = ndimage.label(~leg)
    for k in range(1, nlab + 1):
        cols = np.nonzero(lab == k)[0]
        if len(cols) <= crotch and cols[0] > u0 and cols[-1] < u1 - 1:
            leg[cols] = True
    away = ndimage.distance_transform_edt(~leg)
    allowed = belly_run * np.clip(1.0 - (away - 1.0) / fillet, 0.0, 1.0)
    # rows of its own underside a column keeps: never more than a column nearer to the leg keeps (the two pairs
    # come from different drawings; where the lower belly of one ends, a tooth would hang below the line)
    depth = np.minimum(runs, allowed)
    lab, nlab = ndimage.label(~leg)
    for k in range(1, nlab + 1):
        cols = np.nonzero(lab == k)[0]
        a0, b0 = int(cols[0]), int(cols[-1])
        mid = (a0 + b0) // 2
        m = float(belly_run)
        for x in range(a0, mid + 1):
            m = min(m, float(depth[x]))
            depth[x] = m
        m = float(belly_run)
        for x in range(b0, mid, -1):
            m = min(m, float(depth[x]))
            depth[x] = m
    # a spot that sits lower on this drawing's flank must not peep out below the line, neither in the strip that is kept nor beside it
    gap = ndimage.distance_transform_edt(leg)
    lit = canon[np.clip(bank.U[u0:u1].astype(int) - 1, 0, h - 1), np.arange(u0, u1)]; lit = float(np.median(lit[lit[:, 3] > 200][:, :3])) if (lit[:, 3] > 200).any() else 0.0
    legs_at = solid & (np.arange(h)[:, None] > bank.U[None, :] + 16); legs_at[:, :u0] = False; legs_at[:, u1:] = False
    striped = legs_at.any() and float((low[..., :3].mean(axis=2)[legs_at] < 0.22 * lit).mean()) > 0.01      # stripes as black as that further down too: black at the top is one of them
    for x in np.nonzero(gap <= 8)[0] if not striped else ():
        y0 = int(bank.U[x]) + 3
        if x < u0 or x >= u1 or canon[y0 - 4, x, 3] <= 200:
            continue
        c = canon[y0 - 4, x, :3].astype(np.float32); ys = np.arange(y0 - 2, y0 + max(int(depth[x]) + 3 if gap[x] == 0 else 0, belly_run // 2))
        # black on white only: the dark stripes of a tabby's leg are its own (they stay above a quarter of the belly's lightness)
        part = np.clip((0.22 - low[ys, x, :3].mean(axis=1) * 255.0 / np.maximum(low[ys, x, 3], 1.0) / max(c.mean(), 1.0)) / 0.08, 0, 1) * (1.0 - gap[x] / 9.0)
        low[ys, x, :3] += (c[None, :] * low[ys, x, 3:4] / 255.0 - low[ys, x, :3]) * part[:, None]
    parted = np.zeros((h, w), bool)
    zb = np.zeros((h, w), np.float32)
    faint = low[..., 3] > 24
    for x in np.nonzero(~leg)[0]:
        y0 = int(bank.U[x]) + 3
        zb[top[x]:y0, x] = 1.0
        if runs[x] > depth[x] or depth[x] <= 0:          # soft cut along a line that slopes up to the leg
            cut = y0 - 1 + depth[x]
            # ... down to where this column's strip below the body ends, half-transparent rows included (the
            # edge column of a cut-off piece is never solid, and would be left hanging as a thin tick)
            reach = max(40, belly_run + 14, runs[x] + 6)
            col = faint[y0:y0 + reach, x]
            deep = int(np.argmin(col)) if not col.all() else reach
            hard = solid[y0:y0 + reach, x]                  # a bent knee further down, joined by its soft edge only, is not this strip
            again = np.nonzero(hard[runs[x]:])[0]
            if len(again) and runs[x] + again[0] < deep:
                deep = runs[x] + int(np.argmin(low[y0 + runs[x]:y0 + runs[x] + again[0] + 1, x, 3]))
                yb = min(y0 + max(runs[x], deep), h)
                low[int(cut):yb, x] *= np.clip(cut + 1.0 - np.arange(int(cut), yb), 0.0, 1.0)[:, None]
                continue
            ya, yb = int(cut), y0 + max(runs[x], deep) + 3
            low[ya:yb, x] *= np.clip(cut + 1.0 - np.arange(ya, yb), 0.0, 1.0)[:, None]
    z = np.maximum(z, ndimage.gaussian_filter(zb, feather))
    # beside the canonical tail only thick things stay (a leg, with its soft edge): strips and faint rims of a
    # frame's own tail go
    if tzone.any():
        thick = ndimage.binary_opening(solid & ~T, structure=_DISC4)
        keep = ndimage.binary_dilation(thick, iterations=3)
        if g.hangs and not g.tail:
            # above the tail nothing of a frame's own shows; below it only what goes on down as a leg
            low_T = np.where(T.any(axis=0), h - 1 - np.argmax(T[::-1], axis=0), -1)
            under = np.arange(h)[:, None] > low_T[None, :]
            lab, n = ndimage.label(thick & under)
            legs = np.unique(lab[thick & under & ~tzone])
            keep = ndimage.binary_dilation(np.isin(lab, legs[legs > 0]), iterations=3) & under
            cx = np.nonzero(T.any(axis=0))[0]
            if len(cx):
                over = (np.arange(h)[:, None] >= g.hip_y - 8) & ~under & ~T & (canon[..., 3] < 128)
                over[:, cx.max() + 1:] = False
                over[:, :cx.min()] = True
                low[over] = 0
        low[tzone & ~keep] = 0
        if g.hip_y is not None and g.tail and not g.hangs and paws:
            # around the tip of the tail: what lies further back than the heel of the hindmost paw is a frame's own tail, bent along with its leg.
            # Left standing it makes the tip thicker for as long as that drawing is shown
            leg_l = float(bank.ground - g.hip_y); end = int(np.nonzero(T.any(axis=1))[0].max()); heel_x = min(x for x, _ in paws)
            up = np.arange(h, dtype=np.float32)[:, None]; reach = 0.16 * leg_l + 0.5 * np.clip(bank.ground - up, 0, None)     # a hock stands further back than its heel
            back = np.clip(np.arange(w, dtype=np.float32)[None, :] - (heel_x - reach), 0.0, 2.0) / 2.0
            near = ndimage.binary_dilation(tzone, iterations=max(8, int(0.1 * leg_l))) & ~T
            low *= np.where((up >= end - 0.2 * leg_l) & near, back, 1.0)[..., None]
            # ... and what that cut leaves of it, a splinter beside the tail: a leg is thicker
            r = max(3, int(0.045 * leg_l)); yy, xx = np.mgrid[-r:r + 1, -r:r + 1]
            stout = ndimage.binary_opening((low[..., 3] > 128) & ~T, structure=yy * yy + xx * xx <= r * r)
            wide = ndimage.binary_dilation(stout, iterations=2)
            lab, n = ndimage.label((low[..., 3] > 24) & ~T & ~wide & near & (up >= end - 0.35 * leg_l)); parts, _ = ndimage.label(stout)
            for k in range(1, n + 1):                    # a thin piece between two stout ones is the shank of a lifted leg
                piece = lab == k; met = np.unique(parts[ndimage.binary_dilation(piece, iterations=4)])
                if (met > 0).sum() < 2:
                    low[piece] = 0
        if g.hip_y is not None and g.tail and not g.hangs:
            free = tail_free(T, canon); off = own_tail(low[..., 3] > 40, T, g.hip_y, g.tail_end, paws=paws); front = own_front(H[..., 3] > 128, T, free)
            off = spare_legs(off, front, _hair(T))
            off |= round_crotch(off, T, canon[..., 3] < 128, free)
            low[off] = 0; low[ndimage.binary_dilation(off, iterations=1) & ~T & (low[..., 3] < 200)] = 0
            parted = leg_behind(low, T, front, 0.085 * (bank.ground - g.hip_y))
        if g.hip_y is not None and g.tail:
            # behind the root of the tail there is nothing: the frame's own rump or tail must not stand out there
            solid_c = canon[..., 3] > 128
            for y in range(max(0, g.hip_y - 8), min(h, int(np.median(bank.U[u0:u1])) + 4)):
                if T[y].any() and solid_c[y].any() and abs(int(np.argmax(T[y])) - int(np.argmax(solid_c[y]))) <= 3:
                    low[y, :int(np.argmax(solid_c[y]))] = 0
    fade = getattr(bank, "fade", None)                   # only where the frame has something there itself
    if fade is not None:
        z = np.maximum(z, fade * np.clip(ndimage.distance_transform_edt(low[..., 3] > 200) / 7.0 - 0.3, 0.0, 1.0))
    zz = z[..., None]
    out = pm(canon) * zz + low * (1 - zz)
    if g.hip_y is not None:
        out[..., :3] += _slow_tones(canon, low, z, g) * out[..., 3:4] / 255.0
        out[..., :3] = np.clip(out[..., :3], 0, out[..., 3:4])
    al = out[..., 3:4]
    rgb = np.where(al > 0.5, out[..., :3] * 255.0 / np.maximum(al, 1e-3), 0)
    # along the canonical underside two half-faded edges add up to a band several rows thick and half
    # transparent: there the edge is made crisp again
    crisp = np.zeros((h, w), bool)
    for x in np.nonzero(~leg)[0]:
        crisp[max(int(bank.U[x]) - 3, 0):int(bank.U[x]) + 12, x] = True
    a1 = al[..., 0]
    a1[crisp] = 255.0 * np.clip((a1[crisp] / 255.0 - 0.38) / 0.24, 0.0, 1.0)
    res = np.clip(np.concatenate([rgb, al], axis=2) + 0.5, 0, 255).astype(np.uint8)
    if g.hip_y is not None:                              # crumbs a bent drawing leaves beside a paw or a tail
        lab, n = ndimage.label(res[..., 3] > 24)
        if n > 1:
            sizes = ndimage.sum(res[..., 3] > 24, lab, range(1, n + 1))
            res[np.isin(lab, 1 + np.nonzero(sizes < 0.02 * sizes.max())[0])] = 0
    leave = None
    if g.hip_y is not None and g.tail and not g.hangs and tail_free(T, canon) is not None:
        res = no_tooth(res, T, tail_free(T, canon), 0.045 * (bank.ground - g.hip_y))
        if parted.any():                                 # the edge of a leg that was cut free from the frame's own tail: no spur at its end
            near = np.clip(ndimage.gaussian_filter((ndimage.distance_transform_edt(~parted) <= 7).astype(np.float32), 2.0), 0, 1) * ~T
            res = _round(res, np.where(ndimage.distance_transform_edt(~T) <= 1.5, 0, near).astype(np.float32), 2.0, 2.6)
    if g.hip_y is not None and g.tail and not g.hangs:   # a hock that comes close to the hanging tail is not grown together with it
        free = tail_free(T, canon)
        leave = (canon[..., 3] < 128) & (np.arange(h)[:, None] > free + 6) & (np.arange(w)[None, :] < g.root["hind"][0]) if free is not None else None
        if free is not None:                             # ... nor is the top of the gap filled up: it is open in the reference too
            leave |= crotch_gap(T, canon[..., 3] < 128, free) & (np.arange(h)[:, None] <= free + 6)
            leave |= ndimage.binary_dilation(parted, iterations=1) & ~T
    if g.hip_y is not None:                              # nor do two paws that pass each other closely
        apart = np.broadcast_to(np.arange(h)[:, None] > g.hip_y + 0.55 * (bank.ground - g.hip_y), (h, w)); leave = apart if leave is None else leave | apart
    return seal(round_step(res, g.head_box), keep_out=(g.head_box[0], g.head_box[1]), leave=leave)


def _slow_tones(canon, low, z, g, wide=14.0, most=32.0):
    """Hair is taken over from one drawing to the other within a few pixels, light and shade over many more: otherwise the
    edge between a shaded and a bright rump is seen as a patch.  Returns what to add to the sharp mixture of the two
    (low: premultiplied, z: weight of the reference drawing); on the hind quarters only."""
    both = ((canon[..., 3] > 240) & (low[..., 3] > 240)).astype(np.float32)
    x0 = max(0, int(g.root["hind"][0]) - 90)
    x1 = min(z.shape[1], int(g.under[0]) + 60)
    cut = (slice(max(0, g.hip_y - 90), None), slice(x0, x1))
    add = np.zeros(canon.shape[:2] + (3,), np.float32)
    w = both[cut]
    n = np.maximum(ndimage.gaussian_filter(w, 10.0), 1e-2)
    d = ndimage.gaussian_filter((low[cut][..., :3] - canon[cut][..., :3].astype(np.float32)) * w[..., None], (10.0, 10.0, 0)) / n[..., None]
    zw = ndimage.gaussian_filter(z[cut] * w, wide) / np.maximum(ndimage.gaussian_filter(w, wide), 1e-2)
    xx = np.arange(x0, x1, dtype=np.float32)
    yy = np.arange(cut[0].start, canon.shape[0], dtype=np.float32)
    side = np.clip((x1 - xx) / 50.0, 0, 1)[None, :] * np.clip((yy - cut[0].start) / 40.0, 0, 1)[:, None]
    add[cut] = np.clip(d, -most, most) * ((z[cut] - zw) * side)[..., None]
    return add


def meet_rump(img, canon, g, T, reach=26.0):
    """Above hip_y the rump is the reference drawing's, below it the frame's own.  Where the two outlines stand apart
    there, the frame's thigh is shifted to meet the reference: fully at hip_y, fading to nothing half-way down
    to the ground, and only near the back edge.  Rows the reference tail covers do not count."""
    h, w = img.shape[:2]
    y0, x1 = g.hip_y, int(g.root["hind"][0])
    d, at = [], []
    for y in range(y0 - 3, min(h, y0 + 4)):
        a, b = canon[y, :x1, 3] > 128, img[y, :x1, 3] > 128
        if a.any() and b.any() and not T[y].any():
            d.append(int(np.argmax(a)) - int(np.argmax(b))); at.append(int(np.argmax(a)))
    if not d:
        return img
    off = float(np.clip(np.median(d), -reach, reach))
    if abs(off) < 1.0:
        return img
    yy, xx = np.mgrid[0:h, 0:w].astype(np.float32)
    ex = float(np.median(at))
    down = 1.0 - smoothstep((yy - y0) / max(1.0, 0.45 * (g.ground - y0)))
    along = 1.0 - smoothstep((xx - ex - 10.0) / max(20.0, float(x1) - ex + 20.0))
    return warp(img, (off * down * along).astype(np.float32), np.zeros((h, w), np.float32))


def meet_chest(img, canon, g, reach=26.0):
    """The same at the front: above the lower edge of the head box the chest is the reference drawing's, below it
    the frame's own.  The frame's chest is shifted to meet it there, fading to nothing half-way down to the ground."""
    h, w = img.shape[:2]
    y0, x0 = int(g.head_box[1]), int(g.root["fore"][0])
    d, at = [], []
    for y in range(y0 - 3, min(h, y0 + 4)):
        a, b = canon[y, x0:, 3] > 128, img[y, x0:, 3] > 128
        if a[0] and b[0]:                                # from the shoulder forward to the first gap
            ea, eb = (int(np.argmin(v)) if not v.all() else len(v) for v in (a, b))
            d.append(ea - eb); at.append(x0 + ea)
    if not d:
        return img
    off = float(np.median(d))
    if abs(off) < 1.0 or abs(off) > reach:
        return img
    yy, xx = np.mgrid[0:h, 0:w].astype(np.float32)
    ex = float(np.median(at))
    down = 1.0 - smoothstep((yy - y0) / max(1.0, 0.45 * (g.ground - y0)))
    along = smoothstep((xx - x0) / max(12.0, ex - max(0.0, -off) - 6.0 - x0))
    return warp(img, (off * down * along).astype(np.float32), np.zeros((h, w), np.float32))


def meet_belly(fore, hind, g, seam, reach=30.0):
    """The two pairs come from different drawings, whose bellies can hang at different heights where they are joined.
    The front picture's belly is shifted up or down to meet the other one at the seam, fading out towards the front leg."""
    h, w = fore.shape[:2]
    mid = g.hip_y

    def bottom(img):
        v = []
        for x in range(int(seam) - 3, int(seam) + 4):
            col = img[mid:, x, 3] > 128
            if col[0]:
                v.append(mid + (int(np.argmin(col)) if not col.all() else len(col)))
        return float(np.median(v)) if len(v) > 3 else None
    a, b = bottom(hind), bottom(fore)
    limit = mid + 0.75 * (g.ground - mid)                # lower than that it is a leg, not a belly
    if a is None or b is None or max(a, b) > limit or not 1.0 <= abs(a - b) <= reach:
        return fore
    yy, xx = np.mgrid[0:h, 0:w].astype(np.float32)
    x1 = float(g.root["fore"][0])
    along = 1.0 - smoothstep((xx - seam - 8.0) / max(30.0, x1 - seam - 8.0))
    low = max(a, b)
    down = smoothstep((yy - mid) / max(1.0, min(a, b) - mid)) * \
        (1.0 - smoothstep((yy - low - 4.0) / max(1.0, 0.6 * (g.ground - low))))      # a paw stays on the ground
    return warp(fore, np.zeros((h, w), np.float32), ((a - b) * down * along).astype(np.float32))


def round_step(img, head_box, band=12, sigma=3.0):
    """Under the head box the outline changes from the reference drawing's (above) to the frame's own (below).
    The two chests rarely meet to the pixel, which leaves a small step in the outline there.  In a narrow band
    around that line the outline is rounded off: alpha is blurred and hardened again, so a step of a few pixels
    becomes a slope.  Only pixels on the outline change; the fur inside is left alone."""
    hx, hy = int(head_box[0]), int(head_box[1])
    h, w = img.shape[:2]
    y0, y1, x0 = max(0, hy - band), min(h, hy + band), max(0, hx - band)
    pad = int(3 * sigma) + 1
    Y0, Y1, X0 = max(0, y0 - pad), min(h, y1 + pad), max(0, x0 - pad)
    f = img[Y0:Y1, X0:].astype(np.float32)
    al = f[..., 3:4] / 255.0
    pm = ndimage.gaussian_filter(np.concatenate([f[..., :3] * al, al], axis=2), (sigma, sigma, 0))
    ab = pm[..., 3]
    hard = np.clip((ab - 0.5) * 5.0 + 0.5, 0.0, 1.0)
    edge = (ab > 0.04) & (ab < 0.96)
    edge[:y0 - Y0] = False; edge[y1 - Y0:] = False; edge[:, :x0 - X0] = False
    fade = np.clip(1.0 - np.abs(np.arange(Y0, Y1) - hy) / float(band), 0.0, 1.0)[:, None]   # nothing changes at the band's rim
    new_a = al[..., 0] * (1 - fade) + hard * fade
    rgb = np.where(al > 0.5, f[..., :3], pm[..., :3] / np.maximum(ab[..., None], 1e-3))
    out = img.copy()
    sub = out[Y0:Y1, X0:]
    sub[..., :3][edge] = np.clip(rgb[edge] + 0.5, 0, 255).astype(np.uint8)
    sub[..., 3][edge] = np.clip(new_a[edge] * 255.0 + 0.5, 0, 255).astype(np.uint8)
    return out


def seal(img, r=3, thr=250, keep_out=None, hole=150, leave=None):
    """Closes slits and pinholes inside the silhouette that are narrower than 2r: the seam beside the canonical
    tail, where a frame's own rump does not quite reach it, and single holes where two layers meet.  They get
    the colour of what surrounds them.  Windows of at most `hole` pixels that the body encloses on all sides are
    closed too.  keep_out=(x, y): nothing is touched right of x and above y (whiskers).  leave: slits that belong there."""
    al = img[..., 3]
    M = al >= 128
    disc = np.hypot(*np.mgrid[-r:r + 1, -r:r + 1]) <= r + 0.3
    pad = r + 1
    C = ndimage.binary_closing(np.pad(M, pad), structure=disc)[pad:-pad, pad:-pad]
    inside = ndimage.binary_erosion(C, iterations=1)
    bad = inside & (al < thr)
    if leave is not None:
        bad &= ~leave
    # ... and small windows fully enclosed by the body (between tail, rump and a lifted thigh)
    lab, n = ndimage.label(~M)
    if n > 1:
        outer = set(np.unique(np.concatenate([lab[0], lab[-1], lab[:, 0], lab[:, -1]])))
        sizes = ndimage.sum(~M, lab, range(1, n + 1))
        for k in range(1, n + 1):
            if k not in outer and sizes[k - 1] <= hole:
                bad |= ndimage.binary_dilation(lab == k, iterations=2) & (al < thr)
    if keep_out is not None:
        bad[:int(keep_out[1]), int(keep_out[0]):] = False
    if not bad.any():
        return img
    wgt = (al >= thr).astype(np.float32)
    den = ndimage.gaussian_filter(wgt, 2.0)[..., None]
    num = np.stack([ndimage.gaussian_filter(img[..., c].astype(np.float32) * wgt, 2.0) for c in range(3)], axis=-1)
    fill = num / np.maximum(den, 1e-3)
    a = (al.astype(np.float32) / 255.0)[..., None]
    mix = img[..., :3].astype(np.float32) * a + fill * (1 - a)
    out = img.copy()
    out[..., :3][bad] = np.clip(mix[bad] + 0.5, 0, 255).astype(np.uint8)
    out[..., 3][bad] = 255
    return out


def _round(img, fade, sigma, gain):
    """The outline inside `fade` (0..1 per pixel) is blurred and hardened again; the fur inside is left alone."""
    f = img.astype(np.float32)
    al = f[..., 3:4] / 255.0
    pm = ndimage.gaussian_filter(np.concatenate([f[..., :3] * al, al], axis=2), (sigma, sigma, 0))
    ab = pm[..., 3]
    hard = np.clip((ab - 0.5) * gain + 0.5, 0.0, 1.0)
    edge = (ab > 0.02) & (ab < 0.98) & (fade > 0)
    new_a = al[..., 0] * (1 - fade) + hard * fade
    rgb = np.where(al > 0.5, f[..., :3], pm[..., :3] / np.maximum(ab[..., None], 1e-3))
    out = img.copy()
    out[..., :3][edge] = np.clip(rgb[edge] + 0.5, 0, 255).astype(np.uint8)
    out[..., 3][edge] = np.clip(new_a[edge] * 255.0 + 0.5, 0, 255).astype(np.uint8)
    return out


def meet_thigh(bank, img, canon, most=16.0):
    """The drawings are not equally bright.  Where the thigh of this one takes over from the reference drawing it is brought
    to the same brightness; the correction dies away toward the paws."""
    band = getattr(bank, "band", None)
    if band is None:
        return img
    g = bank.geom
    y0, y1 = int(band[0]) - 4, int(band[1]) + 6
    x0, x1 = int(g.root["hind"][0]) - 40, int(g.under[0]) - 8
    a, b = img[y0:y1, x0:x1].astype(np.float32), canon[y0:y1, x0:x1].astype(np.float32)
    both = (a[..., 3] > 250) & (b[..., 3] > 250)
    both &= a[..., :3].mean(axis=2) > np.percentile(a[..., :3].mean(axis=2)[both], 30) if both.sum() > 50 else False   # not the far leg
    if both.sum() < 50:
        return img
    d = np.clip(np.median(b[both][:, :3], axis=0) - np.median(a[both][:, :3], axis=0), -most, most)
    fall = np.clip((bank.ground - 25.0 - np.arange(img.shape[0], dtype=np.float32)) / max(1.0, bank.ground - 25.0 - band[1]), 0, 1)
    out = img.astype(np.float32); out[..., :3] += d * fall[:, None, None]
    return np.clip(out + 0.5, 0, 255).astype(np.uint8)


def soften_groin(z, canon, groin):
    """The far thigh lies in shadow under the belly, the reference drawing may be bright there: the border between the
    two would show as a dark patch with a straight upper edge.  The reference drawing fades out slowly there instead."""
    h, w = z.shape
    yy, xx = np.mgrid[0:h, 0:w].astype(np.float32)
    window = np.clip(1.7 - 1.7 * np.hypot((xx - groin[0]) / 60.0, (yy - groin[1]) / 60.0), 0, 1)
    inside = np.clip(ndimage.distance_transform_edt(canon[..., 3] > 200) / 9.0 - 0.3, 0, 1)
    wide = ndimage.gaussian_filter(ndimage.binary_dilation(z > 0.5, iterations=10).astype(np.float32), 8.0)
    return wide * inside * window


def drop_loose(img, small=0.01):
    """Scraps of fur that hang in the air beside the animal (a strand left over from a drawing's own tail) go."""
    al = img[..., 3]
    lab, n = ndimage.label(al > 90)
    if n < 2:
        return img
    size = np.bincount(lab.ravel())
    size[0] = 0
    scraps = np.isin(lab, np.nonzero((size > 0) & (size < small * size.max()))[0])
    if not scraps.any():
        return img
    main = ndimage.distance_transform_edt(lab != int(size.argmax()))
    gone = ndimage.binary_dilation(scraps, iterations=4) & (main > 1.5)
    out = img.copy()
    out[..., 3] = np.where(gone, 0, al)
    return out


def belly_fringe(bank, longest=0.16, taper=24, behind=50):
    """The hair that hangs below the underside of the body, as one layer of its own, or None for a coat without it.
    The underside every drawing agrees on (bank.U) runs where the shortest of them ends, so the frames alone show a
    belly cut off along a line.  The hair is taken from the one drawing in which the longest stretch of belly hangs free,
    no leg in front of it, and laid behind every frame: it moves with the body and never changes shape."""
    g = bank.geom
    u0, u1 = g.under
    U = bank.U[u0:u1].astype(int)
    most = longest * (bank.ground - float(np.median(U)))
    best = None
    for f in bank.frames:
        low = pawlib.bottom_line(f[..., 3])[u0:u1]
        free = (low - U <= most) & (low >= U - 3)
        lab, n = ndimage.label(ndimage.binary_opening(free, structure=np.ones(5, bool)))
        for k in range(1, n + 1):
            cols = np.nonzero(lab == k)[0]
            hang = np.maximum(low[cols] - U[cols], 0)
            if len(cols) > 2 * taper and (best is None or len(cols) * (2.0 + np.median(hang)) > best[0]):
                best = (len(cols) * (2.0 + float(np.median(hang))), f, cols, float(np.median(hang)))
    if best is None or best[3] < 0.03 * (bank.ground - float(np.median(U))):
        return None
    _, f, cols, _ = best
    h, w = f.shape[:2]
    layer = np.zeros_like(f)
    yy = np.arange(h)
    first = int(cols[0]) + 6; long = max(1, int(cols[-1]) - 2 * taper - first)
    for c in range(-behind, int(cols[-1]) + 1):
        # further back than the hair hangs free in that drawing its thigh was in front: there the hair goes on, mirrored, until
        # behind the thigh of whatever frame it is laid under (lay_fringe)
        k = abs((first - c + long) % (2 * long) - long) if c < first else 0
        s = first + k if c < first else c
        at = int(U[c]) if c >= first else min(int(U[max(c, 0)]), int(U[first]))      # (the common underside runs down into the thighs there)
        q = yy - at + int(U[s]); q = np.where((q >= 0) & (q < h), q, 0)
        deep = most * float(np.clip((cols[-1] - c) / (2.0 * taper), 0.0, 1.0))      # shorter and shorter toward the front legs
        if 0 <= u0 + c < w:
            layer[:, u0 + c] = f[q, u0 + s]
            layer[:, u0 + c, 3] = (f[q, u0 + s, 3] * np.clip(at + 2 + deep - yy, 0.0, 1.0) * (yy >= at - 6)).astype(np.uint8)
    return layer


def lay_fringe(img, layer, bank, taper=24):
    """The belly's hair behind a frame, from its own thigh on: in a drawing the hair runs right up to the thigh, wherever that is."""
    g = bank.geom; u0, u1 = g.under; h, w = img.shape[:2]; have = np.nonzero((layer[..., 3] > 128).any(axis=0))[0]
    if not len(have):
        return img
    x0 = int(have[0]); U = bank.U.astype(int).copy(); U[:u0] = U[u0]; U[have] = np.argmax(layer[..., 3] > 0, axis=0)[have] + 6      # the line it hangs from
    low = pawlib.bottom_line(layer[..., 3]); deep = max(3, int(np.median((low - U)[x0:u0 + (u1 - u0) // 2])))
    free = np.array([not (img[U[x] + 1:U[x] + deep + 3, x, 3] > 128).all() for x in range(x0, u1)])      # the longest stretch that is
    lab, n = ndimage.label(free); layer = layer.copy()                                                    # not leg is the belly
    if n:
        start = x0 + int(np.nonzero(lab == 1 + int(np.argmax(np.bincount(lab.ravel())[1:])))[0][0])
        if start > x0 + 4:                               # from as deep as the frame's own fur hangs there: no step
            layer[:, :start - 4] = 0; own = pawlib.bottom_line(img[..., 3])[max(0, start - 8):start - 1]; own = float(np.median(own)) - U[start]
            keep = U + 2 + own + (deep + 6 - own) * np.clip((np.arange(w) - start) / (0.6 * taper), 0, 1)
            if 0 <= own < deep + 6:
                layer[..., 3] = (layer[..., 3] * np.clip(keep[None, :] - np.arange(h)[:, None], 0.0, 1.0)).astype(np.uint8)
        else:                                            # no thigh there: it begins little by little
            keep = U + 2 + (deep + 6) * np.clip((np.arange(w) - u0) / float(taper), 0, 1)
            layer[..., 3] = (layer[..., 3] * np.clip(keep[None, :] - np.arange(h)[:, None], 0.0, 1.0)).astype(np.uint8)
    return lay_behind(img, layer)


def lay_behind(img, layer):
    a, b = img.astype(np.float32), layer.astype(np.float32)
    aa, ba = a[..., 3:4] / 255.0, b[..., 3:4] / 255.0
    al = aa + ba * (1 - aa)
    rgb = (a[..., :3] * aa + b[..., :3] * ba * (1 - aa)) / np.maximum(al, 1e-4)
    out = np.clip(np.concatenate([rgb, al * 255.0], axis=2) + 0.5, 0, 255).astype(np.uint8)
    return np.where(al > 1.0 / 255.0, out, 0).astype(np.uint8)


def round_groin(img, groin, r=16):
    """Long fur has no sharp corner where the belly runs into the thigh; the straight underside of a cut would leave one."""
    (gx, gy), h, w = groin, *img.shape[:2]
    y0, y1, x0, x1 = max(0, gy - 40), min(h, gy + 56), max(0, gx - 60), min(w, gx + 60)
    part = img[y0:y1, x0:x1].astype(np.float32); on = part[..., 3] > 128
    yy, xx = np.mgrid[y0:y1, x0:x1]
    disc = np.hypot(*np.mgrid[-r:r + 1, -r:r + 1]) <= r + 0.3
    whole = np.pad(on, r, mode="edge")
    new = ndimage.binary_closing(whole, structure=disc)[r:-r, r:-r] & ~on
    new &= (np.abs(xx - gx) < 34) & (yy > gy - 14) & (yy < gy + 26)
    lab, n = ndimage.label(new)                          # the corner itself, not the little gaps in the fringe
    if not n:
        return img
    new = lab == 1 + int(np.argmax(np.bincount(lab.ravel())[1:]))
    al = np.maximum(part[..., 3], 255.0 * np.clip(ndimage.gaussian_filter((new | on).astype(np.float32), 1.2) * 1.6 - 0.3, 0, 1) * ndimage.binary_dilation(new, iterations=2))
    j = ndimage.distance_transform_edt(part[..., 3] < 235, return_distances=False, return_indices=True)
    fill = ndimage.gaussian_filter(part[j[0], j[1], :3], (1.5, 1.5, 0))
    a = (part[..., 3] / np.maximum(al, 1.0))[..., None]
    out = img.copy()
    out[y0:y1, x0:x1] = np.clip(np.concatenate([np.where(al[..., None] > part[..., 3:4] + 1, part[..., :3] * a + fill * (1 - a), part[..., :3]), al[..., None]], axis=2) + 0.5, 0, 255).astype(np.uint8)
    return out


def smooth_under(img, g, groin=None):
    """Belly, groin and the front of the thigh are where pieces of different drawings meet: the outline there is
    made of stairs, a notch of a few pixels or a cut that is straight as a ruler.  It is rounded off the same way
    as in round_step.  groin = (x, y) of the point where belly and thigh meet: more strongly there (a fold of skin that
    some drawings have and others have not would blink).  The feathering behind the front legs differs from drawing to
    drawing, spiky in one and smooth in the next: its outline is evened out too.  Tail, hocks and paws are not touched."""
    h, w = img.shape[:2]
    leg = g.ground - g.hip_y
    knee = g.hip_y + 0.45 * leg
    x0, x1 = g.root["hind"][0] - 10.0, g.root["fore"][0] + 25.0
    yy, xx = np.mgrid[0:h, 0:w].astype(np.float32)
    if groin is not None:
        img = _round(img, np.clip(1.6 - 1.6 * np.hypot((xx - groin[0]) / 34.0, (yy - groin[1]) / 22.0), 0, 1), 5.0, 5.0)
    fade = np.clip((xx - x0) / 15.0, 0, 1) * np.clip((x1 - xx) / 15.0, 0, 1) * \
        np.clip((yy - g.hip_y + 12.0) / 10.0, 0, 1) * np.clip((knee - yy) / 15.0, 0, 1)
    img = _round(img, fade, 2.2, 2.6)
    wrist = g.ground - 0.2 * leg
    fade = np.clip((xx - g.seam) / 15.0, 0, 1) * np.clip((yy - g.hip_y - 0.2 * leg) / 15.0, 0, 1) * np.clip((wrist - yy) / 12.0, 0, 1)
    return _round(img, fade, 3.2, 3.6)


def leg_tones(bank, i, which, tail=False):
    """(brightness of the near leg, of the far leg, spread of the near leg, first row where the two are apart) of one
    drawing, and how light the far leg is in its strongest colour, measured on the shanks below the point where the two legs run together; None where they never part.
    tail: pixels that are tail (_tail_area): where it touches a leg it would be measured along with it."""
    g = bank.geom
    pw = bank.paws[i][which]
    if len(pw) != 2:
        return None
    f = bank.frames[i]
    M = (f[..., 3] > 128) & ~tail
    try:
        k = near_index(pw, bank.near_spec[i].get(which))
    except ValueError:
        return None
    lum = f[..., :3].astype(np.float32).mean(axis=2)
    for y0 in range(int(g.hip_y), int(bank.ground) - 45, 3):
        lab, _ = ndimage.label(M[y0:])

        def at(p):
            y, x = int(np.clip(p["y"] - 6 - y0, 0, lab.shape[0] - 1)), int(np.clip(p["x"], 0, lab.shape[1] - 1))
            v = lab[max(0, y - 6):y + 7, max(0, x - 6):x + 7]
            v = v[v > 0]
            return int(np.bincount(v).argmax()) if v.size else 0
        n, q = at(pw[k]), at(pw[1 - k])
        if n and q and n != q:
            out = []
            for c in (n, q):
                m = ndimage.binary_erosion(lab == c, iterations=2)
                rows = np.nonzero(m.any(axis=1))[0]
                if not len(rows):
                    return None
                m[int(rows[-1]) - 20:] = False           # the toes have marks of their own
                if m.sum() < 80:
                    return None
                out.append(lum[y0:][m])
                warm = float(np.median(f[y0:][m][:, :3].max(axis=1)))
            return float(np.median(out[0])), float(np.median(out[1])), float(np.percentile(out[0], 80) - np.percentile(out[0], 20)), y0, warm
    return None


def _crossed(bank, i, which, toes=20, least=40):
    """(brightness, mask) of a standing far leg whose near partner is folded in front of it, so that the two never part:
    the leg is followed from its paw up for as long as it is a leg's width.  None where that gives too little."""
    pw = bank.paws[i][which]
    if len(pw) != 2 or not bank.near_spec[i].get(which):
        return None
    k = near_index(pw, bank.near_spec[i].get(which))
    p, q = pw[1 - k], pw[k]
    if not p.get("planted") or q.get("planted"):
        return None
    f = bank.frames[i]
    M, y = f[..., 3] > 128, int(p["y"]) - 4
    a, b = max(0, int(p["x"]) - 4), int(p["x"]) + 5
    mask, wide = np.zeros(M.shape, bool), []
    while y > bank.geom.hip_y:
        lab, _ = ndimage.label(M[y])
        v = lab[a:b][lab[a:b] > 0]
        if not v.size:
            break
        xs = np.nonzero(lab == np.bincount(v).argmax())[0]
        if y < p["y"] - toes:
            if len(wide) >= 8 and len(xs) > 1.35 * np.median(wide):
                break
            wide.append(len(xs))
        mask[y, xs[0]:xs[-1] + 1] = True
        a, b, y = int(xs[0]), int(xs[-1]) + 1, y - 1
    if len(wide) < least:
        return None
    leg = ndimage.binary_erosion(mask, iterations=2)
    leg[int(p["y"]) - toes:] = False
    return float(np.median(f[..., :3].astype(np.float32).mean(axis=2)[leg])), mask


def tail_sample(drawn, line, r=8):
    """Where the tail hangs and how bright it is in the reference drawing as it came from the image model; check_walk.py
    compares the finished frames with it.  None without a tail line or where that part of the picture is empty."""
    if not line:
        return None
    p = np.asarray(line, np.float32); c = np.r_[0, np.cumsum(np.linalg.norm(np.diff(p, axis=0), axis=1))]; t = np.linspace(0.4, 0.8, 9) * c[-1]
    at = np.stack([np.interp(t, c, p[:, 0]), np.interp(t, c, p[:, 1])], 1)
    yy, xx = np.mgrid[0:drawn.shape[0], 0:drawn.shape[1]]
    on = (((yy[None] - at[:, 1, None, None]) ** 2 + (xx[None] - at[:, 0, None, None]) ** 2) <= r * r).any(0) & (drawn[..., 3] >= 245)
    if on.sum() < 150:
        return None
    return dict(drawn=round(float(drawn[..., :3].mean(-1)[on].mean()), 1), line=[[round(float(x), 1), round(float(y), 1)] for x, y in at], r=r)


def _kept_level(bank, log):
    """level_far_legs for all drawings, half of the time of a build.  While other drawings are tried in one place after the other it mostly has the
    same to do each time, so what came out is kept beside the bank (bank.keep) under a hash of all it depends on; the newest four stay."""
    g = bank.geom; folder = getattr(bank, "keep", None); path = None
    if folder:
        h = hashlib.md5(open(__file__, "rb").read())
        h.update(repr([g.root, g.under, g.hip_y, g.seam, g.tail, g.crop, bank.ground, bank.names, bank.paws, bank.near_spec]).encode())
        for a in [bank.U, bank.legzone] + list(bank.frames):
            h.update(np.ascontiguousarray(a).tobytes())
        path = os.path.join(folder, f"level-{h.hexdigest()}.npy")
        try:
            bank.frames[:] = list(np.load(path)); os.utime(path); log("levelled legs: kept from before"); return
        except (OSError, ValueError):
            pass
    level_far_legs(bank, range(len(bank.frames)), log=log)
    if path:
        new = f"{path}.{os.getpid()}"
        with open(new, "wb") as f:
            np.save(f, np.stack(bank.frames))
        os.replace(new, path); old = sorted((f for f in glob.glob(os.path.join(folder, "level-*.npy"))), key=lambda f: os.path.getmtime(f) if os.path.exists(f) else 0)
        for f in old[:-4]:
            try:
                os.remove(f)
            except OSError:
                pass


def level_far_legs(bank, indices, log=print, most=0.35):
    """The image model shades the far legs of some drawings much darker than in others, and not evenly from thigh to
    paw: in the walk that leg blinks.  On a plain coat (near legs of one tone, far legs clearly darker) everything below
    the body that is as dark as a far leg is brought to one common tone.  On other coats, where a marking cannot be told
    from shade, only the shank is evened out.  A leg that really is darker is so in all drawings and stays."""
    g = bank.geom
    for i in indices:                                    # a drawing nothing has changed yet cannot be written into, and parts of it are below
        if not bank.frames[i].flags.writeable:
            bank.frames[i] = bank.frames[i].copy()
    yy, xx = np.mgrid[0:bank.h, 0:bank.w].astype(np.float32)
    # only what hangs below the body is leg: on a white coat the shade under the belly is as dark as a far leg, and
    # evened out with it the flank gets a grey field and a bright spot at the elbow
    u0, u1 = g.under
    line = ndimage.gaussian_filter1d(np.interp(np.arange(bank.w), np.arange(u0, u1), bank.U[u0:u1]), 6.0)
    legs_only = smoothstep((yy - line[None, :] + 6.0) / 20.0)
    front, paws_of, drawn = {}, {}, {i: bank.frames[i].copy() for i in indices}
    for i in indices:                                    # each leg goes with its own pair, also where it reaches across the seam
        p = bank.paws[i]
        two = len(p["hind"]) == 2 and len(p["fore"]) == 2
        sep = 0.5 * (max(q["x"] for q in p["hind"]) + min(q["x"] for q in p["fore"])) if two else float(g.seam)
        front[i] = ndimage.gaussian_filter(bank._front_side(i, bank.legzone, sep, xx).astype(np.float32), 1.0)
    for which in ("hind", "fore"):
        tones = {i: leg_tones(bank, i, which) for i in indices}
        have = {i: t for i, t in tones.items() if t}
        if len(have) < 4:
            continue
        near = float(np.median([t[0] for t in have.values()]))
        spread = float(np.median([t[2] for t in have.values()]))
        far = float(np.median([t[1] for t in have.values()]))
        plain = spread < 34 and near - far > 12
        tail = False if plain else _tail_area(bank)
        if tail is not False:
            again = {i: t for i, t in ((i, leg_tones(bank, i, which, tail)) for i in indices) if t}
            if len(again) >= 4:
                have = again; near, far, spread = (float(np.median([t[k] for t in have.values()])) for k in range(3))
        strong = float(np.median([t[4] for t in have.values()]))
        if plain:                                        # one tone for both pairs, light enough not to look like another leg
            far = max(far, near - 30.0)
        shade, feet = {}, {}
        if not plain:
            feet = {i: v for i, v in ((i, _far_foot(bank, i, which, t[3], tail, xx, yy)) for i, t in have.items()) if v}
            paws_of[which] = _socks(bank, drawn, indices, which, log)
        log("far leg tone", which, "near %.0f far %.0f spread %.0f plain %s" % (near, far, spread, plain),
            " ".join("%s:%.0f" % (bank.names[i], t[1]) for i, t in have.items()))
        for i in indices:
            t = have.get(i)
            f = bank.frames[i].astype(np.float32)
            solid = f[..., 3] > 128
            lum = f[..., :3].mean(axis=2)
            wgt = solid.astype(np.float32)
            soft = ndimage.gaussian_filter(lum * wgt, 4.0) / np.maximum(ndimage.gaussian_filter(wgt, 4.0), 1e-3)
            if plain:
                # how far-like a pixel is, and what it takes to bring its neighbourhood to the common tone
                zone = legs_only * (front[i] if which == "fore" else 1.0 - front[i])
                own = t[1] if t else far
                mid = 0.5 * (near + min(max(own, far), near - 14.0))
                like = np.clip((mid + 4.0 - soft) / 10.0, 0, 1)
                gain = np.clip(far / np.maximum(soft, 40.0), 1 - most, 1 + 2 * most)
                # toes and claws keep their marks: only slow changes of tone are taken out
                gain = ndimage.gaussian_filter(gain, 3.0)
                light = False
                if t:                                    # ... or only its paw and shank are
                    on = _far_piece(bank, i, which, t[3]) > 0.5
                    light = on.sum() > 300 and float(np.percentile(soft[on & solid], 80)) > far + 9
                if t and (own > far + 4 or light):       # a far leg drawn nearly as light as the near one: by its own piece,
                    piece = _far_piece(bank, i, which, t[3])     # and row for row, for it is seldom so from top to bottom
                    on = wgt * (piece > 0.5)
                    own_soft = ndimage.gaussian_filter(lum * on, 9.0) / np.maximum(ndimage.gaussian_filter(on, 9.0), 1e-3)
                    even = np.clip(far / np.maximum(own_soft, 40.0), 1 - most, 1 + 2 * most)
                    gain = gain + (np.where(on > 0, even, gain) - gain) * piece
                    like = np.maximum(like, piece)
                cross = None if t else _crossed(bank, i, which)
                if cross and cross[0] > far + 4:
                    top = np.nonzero(cross[1].any(axis=1))[0][0]     # it fades out slowly towards the leg folded in front
                    part = ndimage.gaussian_filter(cross[1].astype(np.float32), 1.5) * np.clip((yy - top - 2) / 45.0, 0, 1)
                    part = part * np.clip((soft - far) / 8.0, 0, 1)      # what is dark already was not drawn too light
                    gain = gain + (far / cross[0] - gain) * part
                    like = like + (1 - like) * part
                m = 1 + (gain - 1) * like * zone
                if t:                                    # the near leg: no drawing lighter or greyer than the others
                    m += (float(np.clip(near / t[0], 0.85, 1.15)) - 1) * (1 - like) * zone
            elif t and abs(far / t[1] - 1) >= 0.05:
                k = _both(far / t[1], strong / t[4]); piece = _far_piece(bank, i, which, t[3], tail); foot = feet.get(i)
                if foot and len(feet) >= 4:              # a leg in deep shade can end in a paw as light as ever: by its own measure, or it turns white
                    b = _both(*(float(np.median([v[c] for v in feet.values()])) / foot[c] for c in (0, 1))); b = min(k, b) if k > 1 else max(k, b)
                    k = k + (b - k) * np.clip((44.0 - np.hypot(xx - foot[2], yy - foot[3])) / 20.0, 0, 1)
                m = 1 + (np.clip(k, 1 - most, 1 + most) - 1) * piece
            else:
                continue
            if plain and t:                              # the dark gaps between the fringe of the thigh and a leg made lighter
                now = np.maximum(lum * m, 1.0)           # stay as they were and then look like dirt: not quite so dark
                least = far - 30.0
                part = np.clip((t[3] + 12.0 - yy) / 8.0, 0, 1) * zone * solid
                m = m * (1 + (np.clip((least - 0.25 * (least - now)) / now, 1, 1.8) - 1) * part)
            f[..., :3] = np.clip(f[..., :3] * m[..., None] + 0.5, 0, 255)
            bank.frames[i] = f.astype(np.uint8)
            if plain and (t or cross):
                shade[i] = like * zone
        if plain:
            _one_tint(bank, shade, log, which)
        else:
            higher = smoothstep((yy - line[None, :] + 46.0) / 40.0) if which == "hind" else legs_only     # the shade between the thighs is above the belly
            zones = {i: higher * (front[i] if which == "fore" else 1.0 - front[i]) for i in indices}
            _same_tint(bank, zones, have, log, which, tail)
            if spread >= 34:                             # the legs are not of one tone: they have markings
                _same_marks(bank, zones, paws_of.get(which) or {}, log, which, tail)
    for which, socks in paws_of.items():                 # last of all: whatever was done to them on the way is undone first
        _level_socks(bank, socks, drawn, log, which)


def _both(k, q):
    """How much lighter or darker a leg is to be made.  k: by the average of its three colours, q: by the strongest one.  A leg drawn more orange than
    the others is darker by the average only, and made lighter it would glow: both have to call for it, and the smaller change is made."""
    return 1.0 if (k - 1) * (q - 1) <= 0 else min(k, q) if k > 1 else max(k, q)


def _far_foot(bank, i, which, y0, tail, xx, yy, reach=22.0):
    """(lightness by the average of the colours, by the strongest one, x, y) of the paw of the far leg, or None."""
    pw = bank.paws[i][which]; p = pw[1 - near_index(pw, bank.near_spec[i].get(which))]; f = bank.frames[i]
    on = ndimage.binary_erosion(f[..., 3] > 240, iterations=2) & (_far_piece(bank, i, which, y0, tail) > 0.9) & (np.hypot(xx - p["x"], yy - p["y"]) < reach)
    if on.sum() < 120:
        return None
    c = f[on][:, :3].astype(np.float32)
    return float(np.median(c.mean(axis=1))), float(np.median(c.max(axis=1))), p["x"], p["y"]


def _tail_area(bank, least=5.0):
    """Where the tail hangs, a little wider than it is; False without a tail line."""
    line = np.asarray(bank.geom.tail or [], np.float32)
    if len(line) < 2:
        return False
    c = np.r_[0, np.cumsum(np.linalg.norm(np.diff(line, axis=0), axis=1))]; t = np.linspace(0.0, 1.0, 60) * c[-1]
    at = np.stack([np.interp(t, c, line[:, 0]), np.interp(t, c, line[:, 1])], 1); low = at[len(at) // 2:]
    wide = [ndimage.distance_transform_edt(f[..., 3] > 128)[tuple(low[:, ::-1].round().astype(int).clip(0, [bank.h - 1, bank.w - 1]).T)] for f in bank.frames[::7]]
    r = max(least, float(np.median(np.percentile(wide, 30, axis=1)))) + 3.0; on = np.ones((bank.h, bank.w), bool)
    on[tuple(at[:, ::-1].round().astype(int).clip(0, [bank.h - 1, bank.w - 1]).T)] = False
    return ndimage.distance_transform_edt(on) <= r


def _socks(bank, drawn, indices, which, log, reach=46, half=30):
    """White (or merely much lighter) paws on a marked coat: {drawing: [(where, soft mask, near leg?, stands apart?, what of it is seen), ...]},
    empty for a pet without them.  They are no part of the coat: brought to the tint and the shade of the leg above, a white paw turns yellow, blue or grey."""
    seen = []

    def near_of(i, pair):
        pw = bank.paws[i][pair]
        try:
            return near_index(pw, bank.near_spec[i].get(pair)) if len(pw) == 2 else None
        except ValueError:
            return None
    for i in indices:
        pw = bank.paws[i][which]; ni = near_of(i, which)
        # paws and shanks in front of a far one: every near leg's, and those of which nobody knows whose they are
        front = [r for w2 in ("hind", "fore") for q, r in enumerate(bank.paws[i][w2]) if near_of(i, w2) in (None, q)]
        for k, q in enumerate(pw):                       # only what lies around the paw
            y0, y1, x0, x1 = max(0, int(q["y"]) - 96), min(bank.h, int(q["y"]) + 24), max(0, int(q["x"]) - half - 8), min(bank.w, int(q["x"]) + half + 9)
            if y1 - y0 < 20 or x1 - x0 < 20:
                continue
            cut = (slice(y0, y1), slice(x0, x1)); f = drawn[i][cut]; yy, xx = np.mgrid[y0:y1, x0:x1].astype(np.float32)
            solid = f[..., 3] > 200; w = solid.astype(np.float32); lum = f[..., :3].astype(np.float32).mean(axis=2)
            soft = ndimage.gaussian_filter(lum * w, 1.5) / np.maximum(ndimage.gaussian_filter(w, 1.5), 1e-3)
            up = q["y"] - yy; others = [r for w2 in ("hind", "fore") for r in bank.paws[i][w2] if r is not q]
            own = solid & np.all([np.hypot(xx - q["x"], up - 12) < np.hypot(xx - r["x"], r["y"] - yy - 12) for r in others], axis=0) if others else solid
            box = (np.abs(xx - q["x"]) < half) & (up > -14) & own; toes = box & (up > 3) & (up < 13) & (np.abs(xx - q["x"]) < 12); lab, _ = ndimage.label(box & (up < 90))
            v = lab[toes & (lab > 0)]
            if len(v) < 60:
                continue
            leg = (lab == np.bincount(v).argmax()) & (up > reach) & (up < reach + 26); clear = solid.copy()
            for r in front if k != ni else ():
                if r is not q:
                    clear &= np.where(r["y"] - yy < 12, np.hypot(xx - r["x"], r["y"] - yy - 12) > 0.85 * half, np.abs(xx - r["x"]) > 0.75 * half + 0.45 * (r["y"] - yy - 12))
            apart = all(np.hypot(r["x"] - q["x"], r["y"] - q["y"]) > 1.15 * half for r in others)
            seen.append((i, cut, box & (up < reach), toes, soft, float(np.median(soft[toes])), float(np.median(soft[leg])) if leg.sum() > 150 else None, None if ni is None else k == ni, apart, clear))
    ratio = [a / max(b, 1.0) for *_, a, b, _, _, _ in seen if b]
    if len(ratio) < 6 or float(np.median(ratio)) < 1.35 or np.mean(np.array(ratio) > 1.25) < 0.7:
        return {}
    log("light paws", which, "%.1f times as light as the leg above" % float(np.median(ratio))); got = {}
    usual = {side: float(np.median([b for *_, b, n, _, _ in seen if b and (n == side or side is None)] or [90.0])) for side in (True, False, None)}
    for i, cut, box, toes, soft, a, b, near, apart, clear in seen:
        b = min(b or 999.0, 1.1 * usual[near])           # the leg lies level and nothing of it is above the paw, or only the edge of the light part
        if a < 1.08 * b:                                 # (a paw drawn dull is still a light one)
            continue
        lab, _ = ndimage.label(box & (soft > np.sqrt(a * b))); v = lab[toes & (lab > 0)]
        if len(v):
            m = ndimage.binary_dilation(ndimage.binary_fill_holes(lab == np.bincount(v).argmax()), iterations=2) & box
            got.setdefault(i, []).append((cut, ndimage.gaussian_filter(m.astype(np.float32), 1.0), near, apart, clear))
    return got


def _sock_tones(socks, drawn):
    """The colour of every light paw as far as it is seen, {(drawing, number): colour}, and for either leg, near and far, the usual one: that of the paws
    which stand apart from all others."""
    col, usual = {}, {}
    for i, z in socks.items():
        for k, (cut, m, near, apart, clear) in enumerate(z):
            o = drawn[i][cut]; on = (m > 0.95) & (o[..., 3] > 240) & (clear | apart)
            if near is not None and on.sum() > 150:
                col[i, k] = np.median(o[on][:, :3].astype(np.float32), axis=0)
    for side in (True, False):
        c = [v for (i, k), v in col.items() if socks[i][k][2] == side and socks[i][k][3]]
        if len(c) >= 4:
            usual[side] = np.median(np.array(c), axis=0)
    return col, usual


def _level_socks(bank, socks, drawn, log, which, most=0.4):
    """The light paws as they were drawn, not as the levelling of the coat left them; then those of the near leg one shade in every drawing,
    and those of the far leg one shade."""
    for i, z in socks.items():
        for cut, m, *_ in z:
            f = bank.frames[i][cut].astype(np.float32); o = drawn[i][cut].astype(np.float32)
            f[..., :3] += (o[..., :3] - f[..., :3]) * m[..., None]; bank.frames[i][cut] = np.clip(f + 0.5, 0, 255).astype(np.uint8)
    col, usual = _sock_tones(socks, drawn)
    for side, u in usual.items():
        c = {q: v for q, v in col.items() if socks[q[0]][q[1]][2] == side}
        log("light paws", "near" if side else "far", which, "%.0f" % u.mean(), " ".join("%s:%.0f%s" % (bank.names[i], v.mean(), "" if socks[i][k][3] else "*") for (i, k), v in c.items()))
        for (i, k), v in c.items():
            cut, m, _, apart, clear = socks[i][k]; gain = np.clip(u / np.maximum(v, 1.0), 1 - most, 1 + most); f = bank.frames[i][cut].astype(np.float32)
            new = np.clip(f[..., :3] * (1 + (gain - 1) * m[..., None]) + 0.5, 0, 255)
            if not apart:                                # half behind another paw: only what is duller than usual
                new = np.maximum(f[..., :3], new)
            # close to a paw in front of it nothing gets lighter than the usual paw: where the one ends and the other begins is not known to the pixel
            f[..., :3] = np.where(clear[..., None], new, np.minimum(new, np.maximum(f[..., :3], u))); bank.frames[i][cut] = f.astype(np.uint8)


def dull_paws(bank, which, log=lambda *x: None, most=0.4, steep=0.1, top=40.0):
    """What a drawing costs the walk because a paw that is light in the others was drawn so dull in it that levelling does not bring it back
    (_level_socks: `most`): it would go dark for one frame.  {name: cost}, for the drawings where there is any."""
    socks = _socks(bank, bank.frames, range(len(bank.frames)), which, log); out = {}
    if socks:
        col, usual = _sock_tones(socks, bank.frames)
        for (i, k), v in col.items():
            u = usual.get(socks[i][k][2])
            short = 0.0 if u is None else max(0.0, float(u.mean()) / max(1.0, float(v.mean()) * (1 + most)) - 1.0)
            if short > 0:
                out[bank.names[i]] = max(out.get(bank.names[i], 0.0), min(top, (short / steep) ** 2))
        if out:
            log("dull paws", which, " ".join("%s:%.0f" % q for q in sorted(out.items())))
    return out


def _one_tint(bank, shade, log, which, most=0.12):
    """The shade of a far leg is greyish in one drawing and warm in another: equally light, it still blinks.  All get the
    tint most of them have.  shade: drawing -> how much each pixel belongs to its far leg."""
    tint = {}
    for i, part in shade.items():
        on = (part > 0.7) & (bank.frames[i][..., 3] > 240)
        if on.sum() > 400:
            c = np.median(bank.frames[i][on][:, :3].astype(np.float32), axis=0)
            tint[i] = c / c.mean()
    if len(tint) < 4:
        return
    usual = np.median(np.array(list(tint.values())), axis=0)
    log("far leg tint", which, " ".join("%s:%+.0f%%" % (bank.names[i], 100 * (c[0] / usual[0] - 1)) for i, c in tint.items()))
    for i, c in tint.items():
        gain = np.clip(usual / c, 1 - most, 1 + most)
        f = bank.frames[i].astype(np.float32)
        f[..., :3] = np.clip(f[..., :3] * (1 + (gain - 1) * shade[i][..., None]) + 0.5, 0, 255)
        bank.frames[i] = f.astype(np.uint8)


def _tint_by_light(f, on, steps=(45, 70, 95, 120, 150)):
    """The tint (each channel over the mean) of the pixels `on`, for dark hairs, light ones and those between: {step: tint}."""
    c = f[on][:, :3].astype(np.float32); lum = np.maximum(c.mean(axis=1), 1.0); out = {}
    for k in steps:
        q = np.abs(lum - k) < 16
        if q.sum() > 120:
            t = np.median(c[q] / lum[q][:, None], axis=0); out[k] = t / t.mean()
    return out


def _same_tint(bank, zones, parted, log, which, tail=False, most=0.2, alike=0.09):
    """On a striped or spotted coat the legs of one grid come out warmer than those of the next: as light as the others, but the
    stripes and the shade between the thighs are rust in one frame and grey in the next, and the leg blinks.  Every drawing gets the tint that most
    of them have, dark hairs and light ones each their own.  Left alone where near and far leg are really of two
    colours: then the tint of a drawing depends on which leg is seen.  zones: drawing -> which pixels are legs."""
    solid = {i: ndimage.binary_erosion(bank.frames[i][..., 3] > 240, iterations=2) & (zones[i] > 0.9) for i in zones}
    for m in solid.values():
        m[int(bank.ground) - 20:] = False                # the toes have colours of their own
    sides = dict(near=[], far=[])
    for i, t in parted.items():
        far = _far_piece(bank, i, which, t[3], tail); below = (np.arange(bank.h) >= t[3])[:, None] & solid[i]
        for k, on in (("far", below & (far > 0.5)), ("near", below & (far < 0.1))):
            if on.sum() > 250:
                c = np.median(bank.frames[i][on][:, :3].astype(np.float32), axis=0); sides[k].append(c / c.mean())
    if min(map(len, sides.values())) < 3:
        return
    apart = float(np.abs(np.median(sides["near"], axis=0) / np.median(sides["far"], axis=0) - 1).max())
    log("leg tint", which, "near and far differ by %.0f%%%s" % (100 * apart, "" if apart < alike else ": left alone"))
    if apart >= alike:
        return
    _to_usual(bank, zones, solid, log, which, most)
    # and once more the far leg by itself: in its shade it is grey in one drawing and brown in the next, whatever the near one is
    far = {i: np.clip(ndimage.gaussian_filter(_far_piece(bank, i, which, t[3], tail), 1.5), 0, 1) for i, t in parted.items()}
    _to_usual(bank, far, {i: solid[i] & (far[i] > 0.9) for i in far}, log, "far " + which, most)
    _far_light(bank, zones, parted, log, which, tail)


def _same_marks(bank, zones, socks, log, which, tail=False, most=0.5, least=0.08, hair=1.2, seen=4.0, wide=16.0, deep=1.7, shade=0.18):
    """On a striped or spotted coat one grid draws the markings of the legs as thick black bars, the next as thin, faint lines.  Each drawing is right
    by itself, but in the walk the leg changes its coat from one frame to the next.  First every drawing gets the contrast that most of them have,
    measured on what is still seen when the pet is as small as on a desktop and changed between the width of a hair and that of the leg, so no fur
    is blurred.  Then its dark hairs, the middle ones and the light ones get the lightness they have in most drawings, each for itself.  The pattern
    stays as it was drawn; how bold it is no longer differs.  zones: drawing -> which pixels are legs.  tail: where the tail hangs (_tail_area):
    it is no leg, its rings are not measured with the legs' and it stays as it was drawn (check_walk.py holds the tail against the drawing)."""
    ground = int(bank.ground); part = {}
    if tail is not False:
        legs = 1.0 - np.clip(ndimage.gaussian_filter(ndimage.binary_dilation(tail, iterations=5).astype(np.float32), 2.0), 0, 1)
        zones = {i: z * legs for i, z in zones.items()}
    for i in zones:
        f = bank.frames[i]; w = (f[..., 3] > 240).astype(np.float32); on = ndimage.binary_erosion(w > 0, iterations=3) & (zones[i] > 0.9)
        for cut, m, *_ in socks.get(i, ()):              # a white paw is no marking, and nothing above it is dark because the paw is light
            w[cut] *= 1 - np.clip(m / 0.5, 0, 1); on[cut] &= ~ndimage.binary_dilation(m > 0.02, iterations=6)
        on[ground - 24:] = False
        if on.sum() >= 600:
            ys, xs = np.nonzero(zones[i] > 0.02); pad = int(3 * wide)
            cut = (slice(max(0, ys.min() - pad), ys.max() + pad + 1), slice(max(0, xs.min() - pad), xs.max() + pad + 1)); part[i] = (cut, w[cut], on[cut])
    if len(part) < 4:
        return

    def blur(a, w, s):
        return ndimage.gaussian_filter(a * w, s) / np.maximum(ndimage.gaussian_filter(w, s), 1e-3)
    bold = {}
    for i, (cut, w, on) in part.items():
        lum = bank.frames[i][cut][..., :3].astype(np.float32).mean(axis=2); d = (blur(lum, w, seen) - blur(lum, w, wide))[on]
        bold[i] = float(np.percentile(d, 90) - np.percentile(d, 10))
    usual = float(np.median(list(bold.values())))
    gain = {i: float(np.clip(usual / max(c, 1.0), 1 / (1 + most), 1 + most)) for i, c in bold.items()}
    log("leg marks", which, "%.0f" % usual, " ".join("%s:%.2f" % (bank.names[i], k) for i, k in gain.items()))
    for i, k in gain.items():                            # by lightness alone: no stripe changes its colour
        if abs(k - 1) >= least:
            cut, w, on = part[i]; f = bank.frames[i][cut].astype(np.float32); lum = f[..., :3].mean(axis=2); fine = np.maximum(blur(lum, w, hair), 4.0)
            f[..., :3] = np.clip(f[..., :3] * np.clip(1 + (fine - blur(lum, w, wide)) * zones[i][cut] * (k - 1) / fine, 0.4, 2.5)[..., None] + 0.5, 0, 255)
            bank.frames[i][cut] = f.astype(np.uint8)
    tones = {i: np.percentile(blur(bank.frames[i][cut][..., :3].astype(np.float32).mean(axis=2), w, 2.0)[on], (10, 50, 90)) for i, (cut, w, on) in part.items()}
    usual = np.median(list(tones.values()), axis=0)
    log("leg shades", which, "%.0f/%.0f/%.0f" % tuple(usual), " ".join("%s:%.0f/%.0f/%.0f" % (bank.names[i], *v) for i, v in tones.items()))
    for i, own in tones.items():                         # a black bar may get much lighter, nothing gets much darker
        g = np.clip(usual / np.maximum(own, 1.0), [1 / (1 + shade), 1 - shade, 1 - shade], [deep, 1 + shade, 1 + shade])
        if np.abs(g - 1).max() >= 0.04 and own[1] - own[0] >= 4 and own[2] - own[1] >= 4:
            cut, w, on = part[i]; f = bank.frames[i][cut].astype(np.float32)
            f[..., :3] = np.clip(f[..., :3] * (1 + (np.interp(blur(f[..., :3].mean(axis=2), w, hair), own, g) - 1) * zones[i][cut])[..., None] + 0.5, 0, 255)
            bank.frames[i][cut] = f.astype(np.uint8)


def _far_light(bank, zones, parted, log, which, tail=False, most=0.25, long=62, paw=20):
    """The far leg as light in every drawing as in most of them, its shank and its standing paw each for itself: levelled as a whole, or not at all
    where a lifted near leg hides half of it, it stands dark in three frames and light in the next three."""
    yy, xx = np.mgrid[0:bank.h, 0:bank.w].astype(np.float32); near = float(np.median([t[0] for t in parted.values()])); dark = float(np.median([t[1] for t in parted.values()]))
    piece, tone = {}, {}
    for i in zones:
        pw = bank.paws[i][which]
        if len(pw) != 2:
            continue
        try:
            q = pw[1 - near_index(pw, bank.near_spec[i].get(which))]
        except ValueError:
            continue
        f = bank.frames[i]; solid = f[..., 3] > 240; lum = f[..., :3].astype(np.float32).mean(axis=2); up = q["y"] - yy
        if i in parted:
            m = _far_piece(bank, i, which, parted[i][3], tail)
        else:                                            # the near leg is in front of it: what is dark enough around the paw and above it
            w = solid.astype(np.float32); soft = ndimage.gaussian_filter(lum * w, 3.0) / np.maximum(ndimage.gaussian_filter(w, 3.0), 1e-3)
            on = (np.abs(xx - q["x"]) < 34) & (up < long + 24) & (up > -12) & solid & (soft < 0.5 * (near + dark)); lab, n = ndimage.label(ndimage.binary_opening(on, iterations=2))
            if not n:
                continue
            on = lab == np.bincount(lab[lab > 0]).argmax(); m = ndimage.gaussian_filter(ndimage.binary_dilation(on, iterations=2).astype(np.float32), 1.5) * np.clip((long + 24 - up) / 24, 0, 1)
        core = ndimage.binary_erosion(solid, iterations=2) & (m > 0.9); shank = core & (up > paw + 2) & (up < long); foot = core & (up < paw - 4)
        piece[i] = (m, up); tone[i] = (float(np.median(lum[shank])) if shank.sum() > 150 else None, float(np.median(lum[foot])) if foot.sum() > 120 and bank.ground - q["y"] < 6 else None)
    usual = [np.median(v) if len(v) >= 4 else None for v in ([t[k] for t in tone.values() if t[k]] for k in (0, 1))]
    if usual[0] is None:
        return
    log("far leg light", which, "shank %.0f paw %s" % (usual[0], usual[1]), " ".join("%s:%s/%s" % (bank.names[i], *("-" if v is None else "%.0f" % v for v in t)) for i, t in tone.items()))
    for i, (m, up) in piece.items():
        a, b = (None if t is None or u is None else float(np.clip(u / t, 1 - most, 1 + most)) for t, u in zip(tone[i], usual))
        if a is None and b is None:
            continue
        a = b if a is None else a; b = a if b is None else b; low = np.clip((paw + 8 - up) / 16, 0, 1); gain = a + (b - a) * low
        f = bank.frames[i].astype(np.float32); f[..., :3] = np.clip(f[..., :3] * (1 + (gain - 1) * m)[..., None] + 0.5, 0, 255); bank.frames[i] = f.astype(np.uint8)


def _to_usual(bank, part, on, log, name, most):
    """Give the pixels `part` of every drawing the tint which the pixels `on` have in most drawings, by lightness."""
    tint = {i: _tint_by_light(bank.frames[i], on[i]) for i in part}
    usual = {k: np.median([t[k] for t in tint.values() if k in t], axis=0) for k in {k for t in tint.values() for k in t} if sum(k in t for t in tint.values()) >= 4}
    log("leg tint", name, " ".join(bank.names[i] + ":" + "/".join("%+.0f" % (100 * (t[k][0] / t[k][2] / (usual[k][0] / usual[k][2]) - 1)) for k in sorted(t) if k in usual) for i, t in tint.items()))
    for i, t in tint.items():
        ks = sorted(k for k in t if k in usual)
        if not ks:
            continue
        f = bank.frames[i].astype(np.float32); lum = ndimage.gaussian_filter(f[..., :3].mean(axis=2), 0.7)
        gain = np.stack([np.interp(lum, ks, [float(np.clip(usual[k][c] / t[k][c], 1 - most, 1 + most)) for k in ks]) for c in range(3)], axis=2)
        f[..., :3] = np.clip(f[..., :3] * (1 + (gain - 1) * part[i][..., None]) + 0.5, 0, 255); bank.frames[i] = f.astype(np.uint8)


def _paw_span(frame, x, y, rows):
    """(first column, last column + 1, row) of the paw standing at x, y."""
    y, x = int(round(y)), int(np.clip(round(x), 0, frame.shape[1] - 1))
    on = (frame[max(0, y - rows):y + 1, :, 3] > 128).any(axis=0)
    if not on[max(0, x - 6):x + 7].any():
        return None
    x = max(0, x - 6) + int(np.argmax(on[max(0, x - 6):x + 7])) if not on[x] else x
    a = x - int(np.argmin(np.r_[on[:x + 1][::-1], False]))
    return a + 1, x + int(np.argmin(np.r_[on[x:], False])), y


def _paw_flat(frame, a, b, y, usual, leg):
    """1 for a short paw that stands flat and was drawn small, 0 for one that is short because its heel is up.  A flat paw reaches out in front of
    the shank; over raised toes the shank stands right above them.  Made as long as a flat one, such a paw is a size too big and so is its shank."""
    up = _paw_span(frame, 0.5 * (a + b), y - 0.12 * leg, 1)
    return float(np.clip(((b - up[1]) / usual - 0.2) / 0.12, 0, 1)) if up else 0.0


def _squeeze_paw(frame, a, b, y, usual, leg, least, most):
    """The frame with the paw between columns a and b brought to its usual length, or None if there is nothing to do."""
    s = usual / (b - a)
    if abs(s - 1) < least or b - a > 1.6 * usual or b - a < 0.6 * usual:      # (two paws side by side, or toes only)
        return None
    if s > 1:                                            # short because its heel is up, not because it was drawn small
        s = 1 + (s - 1) * _paw_flat(frame, a, b, y, usual, leg)
        if s - 1 < least:
            return None
    s = float(np.clip(s, 1 - most, 1 + most))
    cx, half = 0.5 * (a + b), 0.5 * max(usual, b - a) + 4
    yy, xx = np.mgrid[0:frame.shape[0], 0:frame.shape[1]].astype(np.float32)
    d = xx - cx
    shift = np.clip(d, -half, half) * (1.0 / s - 1.0) * np.clip((half + 22 - np.abs(d)) / 22.0, 0, 1)
    shift *= smoothstep((yy - (y - 0.26 * leg)) / (0.16 * leg))
    return np.clip(warp(frame, -shift, np.zeros_like(shift), refine=False), 0, 255).astype(np.uint8)


def level_paws(bank, indices, log=print, least=0.05, most=0.28):
    """The image model draws a standing paw longer in some drawings than in others: in the walk the paw swells and
    shrinks.  A standing paw much longer or shorter than that pair's usual one is squeezed to size, sideways only."""
    g = bank.geom
    leg = bank.ground - g.hip_y
    rows = max(3, int(0.03 * leg))
    bank.paw_len = {}
    for which in ("hind", "fore"):
        got = []
        for i in indices:
            for p in bank.paws[i][which]:
                r = _paw_span(bank.frames[i], p["x"], p["y"], rows) if p.get("planted") else None
                if r:
                    got.append((i, *r))
        if len(got) < 5:
            continue
        usual = float(np.median([b - a for _, a, b, _ in got]))
        log("paw lengths", which, "usual %.0f" % usual, " ".join("%s:%d" % (bank.names[i], b - a) for i, a, b, _ in got))
        bank.paw_len[which] = usual
        for i, a, b, y in got:
            f = _squeeze_paw(bank.frames[i], a, b, y, usual, leg, least, most)
            if f is None:
                continue
            bank.frames[i] = f
            log("paw levelled", bank.names[i], which, "%d -> %.0f" % (b - a, usual))


def _limb_rings(solid, x, y, reach=88, ring=8):
    """A lifted leg from its toes upwards, in rings of equal way from the toes: (width, centre) per ring, and the map
    of ring numbers.  None where nothing solid is near the paw."""
    h, w = solid.shape
    y0, y1, x0, x1 = max(0, int(y) - 14), min(h, int(y) + 12), max(0, int(x) - 22), min(w, int(x) + 23)
    lab, _ = ndimage.label(solid[y0:y1, x0:x1])          # the standing paw may reach into this window too
    ys, xs = np.nonzero(lab)
    if not len(ys):
        return None
    k = int(np.argmin(np.hypot(ys + y0 - y, xs + x0 - x)))
    ys, xs = np.nonzero(lab == lab[ys[k], xs[k]])
    k = int(np.argmax(ys + 0.3 * xs))
    sy, sx = y0 + int(ys[k]), x0 + int(xs[k])
    a, b = max(0, sy - reach - 2), max(0, sx - reach - 2)
    part = solid[a:sy + reach + 3, b:sx + reach + 3]     # it grows by one pixel a round: no further than this
    seen = np.zeros(part.shape, bool)
    seen[sy - a, sx - b] = True
    near = np.full(part.shape, -1, np.int16)
    near[seen] = 0
    full, cross = np.ones((3, 3)), ndimage.generate_binary_structure(2, 1)
    for q in range(reach):
        grown = ndimage.binary_dilation(seen, structure=full if q % 2 else cross) & part
        near[grown & ~seen] = q // ring
        seen = grown
    num = np.full(solid.shape, -1, np.int16)
    num[a:sy + reach + 3, b:sx + reach + 3] = near
    out = []
    for r in range(reach // ring):
        ys, xs = np.nonzero(num == r)
        out.append((len(ys) / ring / 1.2, (float(xs.mean()), float(ys.mean())) if len(xs) else None))
    return out, num


def _resize_lifted(frame, r, num, sp, ss, shank):
    n = 8
    last = next((k for k in range(4, n) if not r[k][1] or r[k][0] > 1.5 * shank), n)      # (up to where the thigh begins)
    cx = np.array([r[max(k, 2)][1][0] for k in range(last)])
    cy = np.array([r[max(k, 2)][1][1] for k in range(last)])
    sc = np.array([sp if k < 3 else ss for k in range(last)])
    sc = 1 + (sc - 1) * np.clip((last - 0.5 - np.arange(last)) / 2.0, 0, 1)
    near = ndimage.distance_transform_edt(~((num >= 0) & (num < last)), return_indices=True)
    k = num[near[1][0], near[1][1]].clip(0, last - 1)
    k = np.where((num >= 0) & (num < last), num, k)
    f = lambda v: ndimage.gaussian_filter(v[k].astype(np.float32), 3.0)
    X, Y, S = f(cx), f(cy), f(sc)
    other = ndimage.binary_dilation((frame[..., 3] > 128) & ((num < 0) | (num >= last)), iterations=2)
    away = np.clip(1 - near[0] / 14.0, 0, 1) * np.clip(ndimage.distance_transform_edt(~other) / 4.0, 0, 1)
    yy, xx = np.mgrid[0:frame.shape[0], 0:frame.shape[1]].astype(np.float32)
    g = (1.0 / S - 1.0) * away
    return np.clip(warp(frame, -(xx - X) * g, -(yy - Y) * g, refine=False), 0, 255).astype(np.uint8)


def level_bent(bank, frame, which, ends, least=0.08, most=0.25):
    """The same two corrections on a drawing that has been bent to its moment: where the two paws of a pair are pulled
    by different amounts, the one that stands close to the other comes out longer or thicker."""
    leg = bank.ground - bank.geom.hip_y
    for x, y in ends.values():
        if bank.ground - y < 0.03 * leg:
            r = _paw_span(frame, x, bank.ground - 1, max(3, int(0.03 * leg))) if which in bank.paw_len else None
            f = _squeeze_paw(frame, *r, bank.paw_len[which], leg, least, most) if r else None
            frame = frame if f is None else f
        elif which in bank.lift_size and bank.ground - y > 0.07 * leg:
            got = _limb_rings(frame[..., 3] > 128, x, y)
            if not got or not all(c for _, c in got[0][:7]):
                continue
            size, base = [np.mean([w for w, _ in got[0][q]]) for q in (PAW, SHANK)], bank.lift_size[which]
            if size[0] > 1.45 * base[0] or size[1] > 1.45 * base[1]:
                continue
            sp, ss = (float(np.clip(base[k] / size[k], 1 - most, 1 + most)) for k in (0, 1))
            if max(abs(sp - 1), abs(ss - 1)) >= least:
                frame = _resize_lifted(frame, *got, sp, ss, base[1])
    return frame


PAW, SHANK = slice(1, 3), slice(3, 6)                    # rings of _limb_rings


def level_lifted(bank, indices, log=print, least=0.07, most=0.25):
    """The same for a paw in the air and its shank: in some drawings the image model makes that leg a size bigger, and
    in the walk the foot swells for a frame or two.  Paw and shank are each brought to the usual size about the ankle
    and about the leg's own middle line.  Where the leg lies against another one nothing can be measured or changed."""
    bank.lift_size = {}
    for which in ("hind", "fore"):
        got = {}
        for i in indices:
            pw = bank.paws[i][which]
            up = [p for p in pw if not p.get("planted")]
            if len(pw) != 2 or len(up) != 1:
                continue
            r = _limb_rings(bank.frames[i][..., 3] > 128, up[0]["x"], up[0]["y"])
            if r and all(c for _, c in r[0][:7]):
                got[i] = r
        if len(got) < 6:
            continue
        size = {i: (np.mean([w for w, _ in r[PAW]]), np.mean([w for w, _ in r[SHANK]])) for i, (r, _) in got.items()}
        base = [float(np.median([v[k] for v in size.values()])) for k in (0, 1)]
        clean = [i for i in got if size[i][0] < 1.45 * base[0] and size[i][1] < 1.45 * base[1]]
        if len(clean) < 6:
            continue
        base = [float(np.median([size[i][k] for i in clean])) for k in (0, 1)]
        bank.lift_size[which] = base
        log("lifted leg", which, "usual paw %.0f shank %.0f" % tuple(base), " ".join("%s:%.0f/%.0f" % (bank.names[i], *size[i]) for i in clean))
        for i in clean:
            r, num = got[i]
            sp, ss = (float(np.clip(base[k] / size[i][k], 1 - most, 1 + most)) for k in (0, 1))
            if abs(sp - 1) < least and abs(ss - 1) < least:
                continue
            bank.frames[i] = _resize_lifted(bank.frames[i], r, num, sp, ss, base[1])
            log("lifted leg levelled", bank.names[i], which, "paw x%.2f shank x%.2f" % (sp, ss))


def _far_piece(bank, i, which, y0, tail=False, near=False):
    """Soft mask of the far leg (near: of the near one) below row y0, where the two legs of a pair are apart."""
    pw = bank.paws[i][which]; k = near_index(pw, bank.near_spec[i].get(which))
    p = pw[k if near else 1 - k]
    lab, _ = ndimage.label(((bank.frames[i][..., 3] > 128) & ~tail)[y0:])
    y, x = int(np.clip(p["y"] - 6 - y0, 0, lab.shape[0] - 1)), int(np.clip(p["x"], 0, bank.w - 1))
    v = lab[max(0, y - 6):y + 7, max(0, x - 6):x + 7]
    v = v[v > 0]
    m = np.zeros((bank.h, bank.w), np.float32)
    if v.size:
        ramp = np.clip(np.arange(lab.shape[0]) / 12.0, 0, 1)[:, None]
        m[y0:] = ramp * ndimage.binary_dilation(lab == np.bincount(v).argmax(), iterations=2)
    return m


def _without_tails(bank, canon_index, log):
    """A tail of another colour than the thighs is taken out of all drawings (tailcut.py).  Returns the reference drawing
    without it and the tail's half-width, or None where tail and thigh are too alike."""
    g = bank.geom
    if not g.tail:
        return None
    drawn = bank.frames[canon_index]
    p = Plume(drawn, g.tail, [(q["x"], q["y"]) for q in bank.paws[canon_index]["hind"]], g.hip_y, bank.ground)
    reach = float(np.clip(p.R, 19.0, 40.0))
    cut = tailcut.TailCut(drawn, g.tail, g.hip_y, bank.ground, reach)
    log("tail told apart by colour", cut.usable, getattr(cut, "told", None), "half-width %.0f" % reach)
    if not cut.usable:
        return None
    bank.frames = [cut.cut(f) for f in bank.frames]
    return bank.frames[canon_index].copy(), reach


def build(bank, model, n_frames=24, canon_index=0, rig=None, keys=None, min_gap=0.035, log=print,
          skip=None, fore_shift=0.25, prefer="", max_rms=16.0, tail_zone=16.0, learn=True, k=1.4, rig_no_tail=None):
    """Returns (frames, info).  keys: optional {"fore": [...], "hind": [...]} to override the automatic choice.
    skip: {"fore": [frame indices], "hind": [...]}: drawings not to use for that pair.
    learn: carry the swinging paws as high as the chosen drawings do (learn_lift) instead of at the model's height."""
    keys = dict(keys or {})
    skip = skip or {}
    if bank.geom.hip_y is not None:
        model.swing_room = LONG_LEGS
    for which in ("fore", "hind"):
        if which not in keys:
            keys[which] = choose_keys(bank.entries(model, which, skip=skip.get(which, ())), min_gap=min_gap,
                                      prefer=prefer, max_rms=max_rms)
            if bank.geom.hip_y is not None:
                keys[which] = even_keys(bank, model, keys[which], bank.entries(model, which, skip=skip.get(which, ())), which, max_rms, log=log)
        log(which, "keys:", [(k["name"], k["side"], round(k["phi"], 3), round(k["rms"], 1)) for k in keys[which]])
    if learn:
        model.pin_lift = learn_lift(model, keys)
        for (w, leg), rows in sorted(model.pin_lift.table.items()):
            log("lift drawn (model)", w, leg, " ".join("%.2f:%.0f(%.0f)" % r for r in sorted(rows)))
    used_i = sorted({k["i"] for w in keys for k in keys[w]} | {canon_index})
    drawn, bare = bank.frames[canon_index].copy(), None
    if bank.geom.hip_y is not None:
        bank.prepare(used_i)                             # where the body ends and the legs begin
        bare = _without_tails(bank, canon_index, log)
        _kept_level(bank, log)
        level_paws(bank, used_i, log=log)
        level_lifted(bank, used_i, log=log)
    bank.prepare(used_i)
    canon = bank.frames[canon_index]
    u0, u1 = bank.geom.under
    if bank.geom.hip_y is not None:                     # long legs: a small distance for them is more pixels
        model.reach_down = 0.2 * (bank.ground - float(np.median(bank.U[u0:u1])))
    g, tail = bank.geom, None
    if g.tail and g.hip_y is not None and bare is not None:
        tail = tailcut.Behind(drawn, bare[0], g.tail, bank.ground, bare[1], k=k)
    elif g.tail and g.hip_y is not None:
        # cut from the drawing as it came: the levelling takes a long tail, which hangs where the far leg is, for a leg in the shade
        tail = Plume(drawn, g.tail, [(p["x"], p["y"]) for p in bank.paws[canon_index]["hind"]], g.hip_y, bank.ground, k=k)
        tail = tail if tail.bushy else None
    if tail is not None and rig_no_tail is not None:
        rig = rig_no_tail                                # that layer sways by itself, the legs beside it must not
    lock = lock_mask(bank, canon, [bank.frames[i] for i in used_i], tail_zone=tail_zone, canon_paws=bank.paws[canon_index]["hind"], plume=tail, log=log)
    cache = {}
    seq = {}
    used = {}
    for which in ("fore", "hind"):
        seq[which], used[which] = [], []
        for j in range(n_frames):                  # one whole stride: in the first half the far leg of the pair swings, in the second the near one
            fr, u = pair_frame(bank, model, keys[which], j / n_frames, which, cache)
            seq[which].append(fr)
            used[which].append(u)
    groin = None
    if g.hip_y is not None:                              # the reference drawing's own: highest point of the underside
        u = bank.U[g.under[0]:g.under[1]]
        gx = g.under[0] + int(np.argmin(u[:max(1, len(u) // 3)]))
        groin = (gx, int(bank.U[gx]))
        log("groin", groin)
        bank.fade = soften_groin(lock[0], canon, groin)
    swaying = None
    if tail is None and rig is not None and rig_no_tail is not None and g.tail and g.hip_y is not None and not g.hangs:
        free = tail_free(lock[1], canon)
        if free is not None:
            swaying = lock[1] & (np.arange(canon.shape[0])[:, None] > free), free
    fringe = belly_fringe(bank) if g.hip_y is not None else None
    log("belly fringe", fringe is not None)
    frames = []
    shift = int(round(fore_shift * n_frames))      # the near fore paw lands fore_shift of a stride after the near hind paw
    for j in range(n_frames):
        t = j / n_frames
        hf = meet_thigh(bank, seq["hind"][j], canon)
        ff = seq["fore"][(j - shift) % n_frames]
        f = compose(bank, hf, ff, canon, lock, paws=list(cache["ends", "hind", round(t, 5)].values()))
        if g.hip_y is not None:
            f = smooth_under(f, g, groin)
        if fringe is not None:
            f = round_groin(lay_fringe(f, fringe, bank), groin)
        if tail is not None:
            e = cache["ends", "hind", round(t, 5)]
            f = tail.over(f, e["near"], e["far"], t)
            if tail.inner is not None:
                f = np.where(tail.inner[..., None], seal(f, r=2), f)  # hairlines between tail and rump, never its fringe
        f = toes_up(drop_loose(f), bank.ground)
        if swaying is not None:
            f = sway_apart(f, *swaying, rig, rig_no_tail, t)
        elif rig is not None:
            f = rig.apply(f, t)
        frames.append(no_pinholes(f))
    return frames, dict(plume=tail is not None, tail=tail_sample(drawn, g.tail), keys={w: [(k["name"], k["side"], k["phi"], k["rms"]) for k in keys[w]] for w in keys},
                        used=used, lock=lock,
                        paws={w: [{k: [round(float(c), 1) for c in v] for k, v in
                                   cache["ends", w, round(((j - (shift if w == "fore" else 0)) % n_frames) / n_frames, 5)].items()}
                                  for j in range(n_frames)] for w in ("fore", "hind")})


def tail_free(T, canon):
    """The first row in which the hanging tail has left the rump: background right beside its inner edge.  None: it never does."""
    h, w = T.shape
    for y in range(h):
        if T[y].any():
            x = int(np.nonzero(T[y])[0][-1])
            if x + 5 < w and (canon[y, x + 2:x + 5, 3] < 128).all():
                return y
    return None


def part_tail(f, tail, free, deep=8, opens=0.5):
    """Tail and legs of a frame as two layers: (which pixels are tail, the picture without them).  The tail keeps its soft edge, but nothing of a
    leg that touches it.  Such a leg goes on behind the tail for a few pixels, each row with its own fur mirrored: when the tail swings away
    there is leg, not a slit of background.  Where the two part, the leg's edge comes out from behind the tail little by little, `opens`
    pixels a row, or the gap would begin with a straight step."""
    h, w = tail.shape; soft = ndimage.binary_dilation(tail, iterations=2) & (np.arange(h)[:, None] > free); touch = np.zeros(h + 2, bool); leg = {}
    for y in np.nonzero(tail.any(axis=1))[0]:
        e = int(np.nonzero(tail[y])[0][-1]); c = np.nonzero(f[y, e + 1:e + 5, 3] > 200)[0]
        if len(c) and (f[y, e + 1 + c[0]:e + 6 + c[0], 3] > 200).all():
            c = e + 1 + int(c[0]); leg[int(y)] = c; soft[y, c:] = False; touch[y + 1] = c - e <= 3
    out = f.copy(); out[soft] = 0; touch = ndimage.binary_opening(ndimage.binary_closing(touch, structure=np.ones(5, bool)), structure=np.ones(5, bool))
    far = ndimage.distance_transform_edt(touch)[1:-1]; rows = [y for y in sorted(leg) if far[y] > 0]
    if rows:
        edge = np.array([leg[y] - min(float(deep), opens * float(far[y])) for y in rows]); lab = np.cumsum(np.diff(np.array([rows[0]] + rows)) > 1)
        for q in np.unique(lab):                         # each stretch of leg by itself
            edge[lab == q] = ndimage.gaussian_filter1d(edge[lab == q], 2.0, mode="nearest")
        for y, x in zip(rows, edge):
            c = leg[y]; x = max(float(x), float(np.argmax(tail[y])) + 1.0); i = int(x)
            if x < c:
                run = f[y, c:c + deep + 2, 3] > 200; m = int(np.argmin(run)) if not run.all() else len(run); q = np.arange(i, c)
                out[y, q] = f[y, c + np.minimum(c - 1 - q, m - 1)]; out[y, i, 3] = int(out[y, i, 3] * (i + 1 - x))
    return soft, out


def sway_apart(f, tail, free, rig, still, t):
    """The tail sways, the legs beside it do not: moved as one picture, a hock close to the tail was drawn along with it.  Above the
    row where the tail leaves the rump everything moves together; below it the legs' share of the sway fades within 30 rows."""
    h, w = f.shape[:2]; both, own = rig.field(t), still.field(t); keep = np.clip((free + 30.0 - np.arange(h)) / 30.0, 0, 1)[:, None]
    from rig import warp

    def layer(x, m, dx, dy):
        x = x.copy()
        if m is not None:
            x[~m] = 0
        x = warp(x, np.asarray(dx, np.float32), np.asarray(dy, np.float32)).astype(np.float32); x[..., :3] *= x[..., 3:] / 255.0
        return x
    tail, legs = part_tail(f, tail, free); a = layer(f, tail, *both); b = layer(legs, None, *(o + (u - o) * keep for u, o in zip(both, own)))
    q = a + b * np.clip((255.0 - a[..., 3:]) / np.maximum(b[..., 3:], 1.0), 0, 1)
    q[..., :3] = np.where(q[..., 3:] > 0.5, q[..., :3] * 255.0 / np.maximum(q[..., 3:], 1e-3), 0)
    return np.clip(q + 0.5, 0, 255).astype(np.uint8)


def no_pinholes(img, most=20, ring=4):
    """See-through spots of a few pixels with solid fur all round them, where two layers meet: on the desktop such a dot flashes up for one
    frame, and check_pack.py refuses the pack for it (smear.pinholes).  The slit between two legs side by side is none."""
    al = img[..., 3]; lab, _ = ndimage.label(al < 250, np.ones((3, 3))); area = np.bincount(lab.ravel()); out = img
    for i, s in enumerate(ndimage.find_objects(lab), 1):
        if area[i] > most:
            continue
        y, x = (slice(max(0, q.start - ring), q.stop + ring) for q in s); spot = lab[y, x] == i; cy, cx = ((q.start + q.stop) // 2 for q in s)
        if al[y, x][spot].min() < 215 and (al[y, x][~spot] >= 250).mean() > 0.95 and (al[max(0, cy - 14):cy + 15, max(0, cx - 14):cx + 15] > 245).mean() > 0.85:
            j = ndimage.distance_transform_edt(spot, return_distances=False, return_indices=True); out = img.copy() if out is img else out
            part = out[y, x]; part[spot] = part[j[0][spot], j[1][spot]]
    return out


def toes_up(f, ground, most=2, reach=45):
    """A paw that pushes off tips its toes a few pixels into the ground: more than `most`, and the leg is shortened by that much above the paw."""
    f = f.copy(); h, w = f.shape[:2]; lab, n = ndimage.label(f[int(ground) - reach // 2:, :, 3] > 128)
    for k in range(1, n + 1):
        ys, xs = np.nonzero(lab == k); dip = int(ys.max()) + int(ground) - reach // 2 + 1 - int(ground)
        if dip <= most or dip > 0.2 * reach:
            continue
        a, b = max(0, xs.min() - 40), min(w, xs.max() + 41); y0 = max(0, int(ground) - 2 * reach); m = min(h, int(ground) + dip + 2)
        # whole at the paw, fading out beside it: the leg is slanting, and a hard edge would cut a notch into it
        cols = np.arange(a, b, dtype=np.float32); near = 1.0 - smoothstep(np.maximum(np.maximum(xs.min() - 4 - cols, cols - xs.max() - 4), 0) / 36.0)
        rows = np.arange(y0, m, dtype=np.float32); down = dip * smoothstep((rows - y0) / (m - dip - y0))
        mx, my = np.meshgrid(cols, rows); my = np.clip(my + down[:, None] * near[None], 0, h - 1)
        z = f.astype(np.float32); z[..., :3] *= z[..., 3:] / 255.0
        q = np.stack([ndimage.map_coordinates(z[..., c], [my, mx], order=1) for c in range(4)], axis=-1)
        q[(rows > ground + 0.5)[:, None] & (near > 0.99)[None]] = 0
        q[..., :3] = np.where(q[..., 3:] > 0, q[..., :3] * 255.0 / np.maximum(q[..., 3:], 1e-3), 0)
        f[y0:m, a:b] = np.clip(q + 0.5, 0, 255).astype(f.dtype)
    return f


def contact_report(frames, model, ground, fore_shift=0.25, half=9, tol=1.5):
    """For every output frame and every paw that stands in the model: how far the lowest solid pixel under the
    paw is from the ground line.  Returns [(frame, leg, x, miss)] for the misses beyond tol (negative: floats)."""
    n = len(frames)
    out = []
    for j, f in enumerate(frames):
        bot = pawlib.bottom_line(np.asarray(f)[..., 3])
        t = j / n
        for leg, which, ph in (("near hind", "hind", t), ("far hind", "hind", t + 0.5),
                               ("near fore", "fore", t - fore_shift), ("far fore", "fore", t - fore_shift + 0.5)):
            x, lift = model.leg(ph % 1.0, which)
            if lift > 0.0:
                continue
            x = int(round(x))
            seen = bot[max(0, x - half):x + half + 1]
            miss = float(seen.max()) - ground if seen.size and seen.max() >= 0 else float("nan")
            if not abs(miss) <= tol:
                out.append((j, leg, x, miss))
    return out


def load_proc(d):
    m = json.load(open(os.path.join(d, "meta.json")))
    frames = [np.asarray(Image.open(os.path.join(d, f"{i:02d}.png")).convert("RGBA")) for i in range(m["n"])]
    return frames, m


def save(frames, out_dir, meta, tick=40):
    os.makedirs(out_dir, exist_ok=True)
    for old in os.listdir(out_dir):
        if old.endswith(".png"):
            os.remove(os.path.join(out_dir, old))
    for i, f in enumerate(frames):
        Image.fromarray(f).save(os.path.join(out_dir, f"{i:03d}.png"))
    m = dict(meta)
    m.update(n=len(frames), durations=[tick] * len(frames), loop=True)
    json.dump(m, open(os.path.join(out_dir, "meta.json"), "w"), indent=1)
