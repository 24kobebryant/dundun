#!/usr/bin/env python3
"""Judge a finished walk, frame by frame, from its pixels alone.  It does not ask how the walk was made.

  check_walk.py <pack_dir>                         every walk row (running-left, running-right) of a finished pack
  check_walk.py <frames_dir>                       a folder of NNN.png with the builder's meta.json (work/walk/out)
  check_walk.py ... --sheet <file.jpg>             also a sheet with every frame enlarged, for looking
  check_walk.py ... --json                         numbers only

What is measured (all lengths on a pet whose silhouette covers 300 x 300 pixels, so big and small pets compare):
  full_cycle   legs half a stride apart, compared with legs one frame apart.  Near 0 = the same half stride is played
               twice and the near and far legs trade places in the middle.  A full stride gives 0.8 to 1.
  slide        a paw on the ground must move back by the same amount in every frame (stride / frames).  rms and worst
               error, as a share of that step.  A paw that sticks and then jumps looks lame.
  ground       the lowest paw of each frame against the ground line.
  even         the largest leg change between two frames against the usual one, and the spread of all of them.
  legs         more than four legs in a frame, or something near the ground that never moves (a piece of a leg left behind).
  stretched    a patch on the legs where the fur runs in level streaks: a drawing was pulled sideways until nothing but streaks was left
               (size of the largest such patch, per 10000 of the pet).
  loose        a scrap of a drawing that hangs beside the pet, attached to nothing.
  body         how far withers, croup and head travel up and down over the stride.  Near 0 = a frozen body on moving legs.
  leg_width    a standing leg or its paw that is much wider in one frame than in the next.
  flat_paw     a standing paw drawn out into a flat flipper: its toes are much thinner than in the other frames of the same step.
  tone         a standing leg that turns lighter or darker from one frame to the next (as a share of its own fur texture,
               so stripes do not count as a jump).
  heel         the hock or wrist of a standing leg that jumps forward for one frame and back again (% of the leg).
  thickness    a leg that gets much thicker or thinner where all four stand apart (named for looking, not a fault).
  spots        a patch of the coat that changes shape between two frames (named for looking: a fold of a striped coat does it too).

With the paw positions of the builder (meta.json, or quality.json of a pack) also:
  swing        in the middle of a swing a paw must not nearly stop and then shoot forward: ratio of neighbouring speeds.
  lifted_size  a lifted leg whose paw AND shank are both larger in one frame than usual.
  paw_turn, shank_turn   the slant of paw and shank: it may turn fast (a landing, a push off), but it must not turn one way
               and straight back in the next frame, in degrees.
  torn_leg     a piece near a lifted paw that hangs on the pet by a thread only: the rest of the leg is missing.
  no_paw       a leg that ends in nothing: how much of the place where its paw should be is empty (1 = all of it).
  tail_shade   how much lighter or darker the tail is than in the drawing it was cut from (share).
  paw_shade    a white paw that is white in one frame and grey or yellow in the next (distance in Lab, tint counted half as much again).
  landing      how much the shank of a hind leg turns in the frame where it comes down (named for looking).

A fault that is only a little over its limit, in three frames at most, is no fault but "must_look": see SLIGHT below.
The limits lie between walks that people accepted and walks they refused: references/examples.md has the numbers.
What no number here sees: a tuft of fur on a leg that comes and goes, and whether it looks like THIS animal.  Look at the frames.
Exit code: 0 every walk passed, 1 a walk failed, 2 nothing to judge.
"""
import argparse, glob, json, os, sys
import numpy as np
from PIL import Image, ImageDraw
from scipy import ndimage as nd
sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "lib", "walk"))
import legs as limb  # noqa: E402

LIMIT = dict(full_cycle=0.45, slide_rms=0.20, slide_max=0.60, ground=2.5, even_max=1.60, even_spread=0.27, left_behind=0.78,
             legs=4, loose=40, stretched=66, body_withers=5.0, body_croup=4.0, body_head=4.0, thickness=1.35,
             paw_width=1.35, leg_width=1.50, tone=1.15, paw_shade=15.5, heel=4.5, swing=1.9, lifted_size=1.22, paw_turn=22.0, shank_turn=42.0, landing=15.0, torn_leg=1.5, no_paw=0.8, flat_paw=1.40, tail_shade=0.06, spots=25.0)
# A little over the limit, in a few frames only: not refused, but "must_look": the independent reviewer has to judge these frames
# at the size of the desktop (review.md).  Only for what one leg does; how far "a little" goes was read off old walks, examples.md.
SLIGHT, SLIGHT_FRAMES = 1.10, 3
ONE_LEG = ("paw_width", "leg_width", "tone", "heel", "swing", "lifted_size", "paw_turn", "shank_turn")
WHY = dict(
    full_cycle="the second half of the stride shows the same drawings as the first: near and far legs trade places. Draw the missing half "
               "(near leg swinging AND far leg swinging, each with its own drawings)",
    slide="a standing paw does not move back evenly: it sticks and then jumps. Correct the paw marks of the drawings around these frames, or draw one more grid for that part",
    ground="the standing paws are not on one line: the pet bobs into the ground or floats",
    even="the legs move in jerks: a drawing is missing or does not fit at these frames. Draw one more grid for that part of the stride",
    legs="more than four legs",
    stretched="the drawing used here was bent much too far, as a rule because near and far leg overlap in it: a smear of streaks instead of a leg. "
              "Leave the drawing out for this frame, or draw one more grid for that part",
    loose="a scrap of a drawing was left beside the pet: redraw or clean the grid it comes from",
    left_behind="something close to the ground never moves: a piece of a leg was left behind next to the walking legs",
    body="the body is frozen while the legs walk",
    leg_width="the drawings of these frames do not agree on how wide the leg is. Choose other drawings there (walk.py --set-fore/--set-hind) or draw the grid again",
    tone="the leg flickers: these drawings have another shade. Choose another drawing for the frame or draw the grid again",
    paw_shade="a white paw is white in one frame and grey or yellow in the next: one of the drawings has it in the shade. Leave that drawing out for the frame (walk.py --not-fore/--not-hind) or draw the grid again",
    heel="two drawings of the same moment do not agree on where the joint is. Leave one of them out (walk.py --not-fore/--not-hind)",
    swing="a paw nearly stops in the air and then jumps: the passing pose is missing. Draw a one-leg grid of that leg passing the standing one",
    lifted_size="one drawing has a larger leg than the others: leave it out, or draw that grid again",
    torn_leg="a leg is torn: only a scrap of it is left. The drawing of this frame does not belong here, or near and far are mixed up in its paw marks",
    no_paw="the paw is missing: the leg ends in nothing in this frame. Two drawings were mixed that do not go together, or a paw mark is in the wrong place. Take one drawing for this frame, not a mix",
    flat_paw="a standing paw is drawn out into a flat flipper. As a rule the drawing is good and the program pulled at it, because the other paw passes right beside it: "
             "take another drawing for this frame (walk.py --set-fore/--set-hind)",
    tail_shade="the tail is not the colour of the drawing: next to the body it looks like another animal's. A program fault (the levelling of the far legs "
               "must not touch the tail), not one of the drawing: report it",
    paw_turn="the paw flips one way and straight back: the drawings are in the wrong order or one does not belong there. Swap or replace it",
    shank_turn="the leg flips one way and straight back: the drawings are in the wrong order or one does not belong there. Swap or replace it",
)


def premul(f):
    f = f.astype(np.float32); a = f[..., 3:] / 255.0
    return np.concatenate([f[..., :3] * a, f[..., 3:]], axis=2)


runs = limb.runs


def follow(ref, imgs, cy, cx, r=18):
    """How far the fur around (cy, cx) of ref has moved in each image (least squares on the gradient)."""
    s0 = nd.gaussian_filter(ref, 1.0); gy, gx = np.gradient(s0)
    y0, x0 = max(0, int(cy - r)), max(0, int(cx - r)); sl = (slice(y0, min(ref.shape[0], int(cy + r))), slice(x0, min(ref.shape[1], int(cx + r))))
    X = np.stack([gy[sl].ravel(), gx[sl].ravel()], 1); M = np.linalg.pinv(X.T @ X) @ X.T
    yy, xx = np.mgrid[sl].astype(float); p = np.zeros(2); out = []
    for im in imgs:
        s = nd.gaussian_filter(im, 1.0)
        for _ in range(15):
            d = -M @ (nd.map_coordinates(s, [yy + p[0], xx + p[1]], order=1) - s0[sl]).ravel(); p = p + d
            if np.abs(d).max() < 0.02:
                break
        out.append(p.copy())
    return np.array(out)


def streaks(f, top, win=9, broad=2.5):
    """The largest patch below row `top` whose shade changes from row to row but not along the rows: (share of the pet, column).
    Fur and stripes that were drawn have grain in both directions; fur that was pulled sideways has not.  The streaks are as fine as the hair
    was: what changes over more than `broad` rows (a bar on a tabby's leg, the edge between a white belly and a dark leg) is taken out first."""
    al = f[..., 3]; ins = nd.binary_erosion(al > 200, iterations=4); L = f[..., :3].mean(-1); part = np.maximum(nd.uniform_filter(ins.astype(np.float32), win), .05)
    mean = lambda x: nd.uniform_filter(np.where(ins, np.abs(x) / 8, 0), win) / part
    along, down, fine = mean(nd.sobel(L, 1)), mean(nd.sobel(L, 0)), mean(nd.sobel(L - nd.gaussian_filter1d(L, broad, axis=0), 0))
    q = ins & (down > 1.0) & (along < 0.33 * down) & (along < 0.5 * fine); q[:int(top)] = False
    lab, k = nd.label(q)
    if not k:
        return 0.0, 0
    size = np.bincount(lab.ravel()); size[0] = 0; j = int(size.argmax())
    return float(size[j] / (al > 128).sum() * 1e4), int(np.nonzero(lab == j)[1].mean())


def colour(rgb):
    """CIE Lab of an sRGB colour."""
    c = np.asarray(rgb, float) / 255.0; c = np.where(c > 0.04045, ((c + 0.055) / 1.055) ** 2.4, c / 12.92)
    x = c @ np.array([[0.4124, 0.2126, 0.0193], [0.3576, 0.7152, 0.1192], [0.1805, 0.0722, 0.9505]]) / np.array([0.9505, 1.0, 1.089])
    f = np.where(x > 0.008856, np.cbrt(x), 7.787 * x + 16 / 116); return np.array([116 * f[1] - 16, 500 * (f[0] - f[1]), 200 * (f[1] - f[2])])


def paw_shades(F, P, tall):
    """White paws whose colour jumps from one frame to the next: [(how much, frame, "near fore")].  Measured in a small disc on the toes; what
    another paw, or the shank of a near leg going up from it, may cover is left out of the disc, and the frame where less than half remains.
    Only for paws that are white as a rule: in a patch of tabby or spotted fur the disc lies now on a stripe and now beside it.  Of the two
    frames the one is named that is further from the usual colour of the paw."""
    n = len(F); r = 0.04 * tall; yy, xx = np.mgrid[0:F.shape[1], 0:F.shape[2]]; out = []
    for w, q in ((w, q) for w in P for q in ("near", "far")):
        c = []
        for i in range(n):
            x, y = P[w][i].get(q, (-9e3, -9e3)); on = ((xx - x) ** 2 + (yy - y + r) ** 2 <= r * r) & (F[i][..., 3] >= 250)
            for w2, q2, a, b in ((w2, q2, *v) for w2 in P for q2, v in P[w2][i].items() if (w2, q2) != (w, q)):
                if q2 == "near" or q == "far":           # a far leg covers no near one
                    on &= (xx - a) ** 2 + (yy - b + r) ** 2 > (1.9 * r) ** 2
                if q2 == "near" and (on & (yy < b)).any():
                    on &= (yy > b - r) | (np.abs(xx - a) > 1.7 * r + 0.45 * (b - r - yy))
            c.append(colour(np.median(F[i][..., :3][on], axis=0)) if on.sum() >= 0.5 * np.pi * r * r else None)
        have = [v for v in c if v is not None]
        if len(have) < 6:
            continue
        usual = np.median(have, axis=0)
        if usual[0] < 65 or np.hypot(*usual[1:]) > 12:
            continue
        far = lambda a, b: float(np.sqrt((a[0] - b[0]) ** 2 + 2.25 * ((a[1:] - b[1:]) ** 2).sum()))
        for i in range(n):
            j = next((k % n for k in (i + 1, i + 2) if c[k % n] is not None), None)
            if c[i] is not None and j is not None:
                out.append((far(c[i], c[j]), i if far(c[i], usual) > far(c[j], usual) else j, f"{q} {w}"))
    return out


def spot_change(F, A, belly, tile=20, reach=5):
    """Per frame, how much the worst patch of the upper body differs from the next frame after it was moved to where it fits best."""
    G = [nd.gaussian_filter(f[..., :3].mean(-1), 1.2) for f in F]; n = len(G)
    core = nd.binary_erosion(A.all(axis=0), np.ones((7, 7))); core[int(belly):] = False; out = []
    spots = [(y, x) for y in range(8, core.shape[0] - tile - 8, tile // 2) for x in range(8, core.shape[1] - tile - 8, tile // 2) if core[y:y + tile, x:x + tile].all()]
    if not spots:
        return [0.0] * n
    ys, xs = (np.array(v) for v in zip(*spots)); y0, y1, x0, x1 = ys.min(), ys.max() + tile, xs.min(), xs.max() + tile; ys, xs = ys - y0, xs - x0
    for i in range(n):
        q, here = G[(i + 1) % n], G[i][y0:y1, x0:x1]; best = np.full(len(ys), np.inf)
        for u in range(-reach, reach + 1):
            for v in range(-reach, reach + 1):           # sums over all tiles at once
                t = np.pad(np.abs(q[y0 + u:y1 + u, x0 + v:x1 + v] - here), ((1, 0), (1, 0))).cumsum(axis=0).cumsum(axis=1)
                best = np.minimum(best, t[ys + tile, xs + tile] - t[ys, xs + tile] - t[ys + tile, xs] + t[ys, xs])
        out.append(float(best.max()) / tile ** 2)
    return out


def hanging_tail(S, belly, leg, mid):
    """The part of S (what never moves, the pet facing right) that is the tail hanging behind the pet.  At the height of the belly, and some way
    above it, the tail is a run of its own, the last one, with air between it and the thigh; from there it is followed down row by row.  A piece
    of a leg hangs from the thigh or from nothing, so it is not found this way.  Where something else touches the tail the run gets wider at
    once and the tail ends there, and what reaches the ground is no tail."""
    edges = lambda y: [tuple(v) for v in np.flatnonzero(np.diff(np.r_[0, S[y].astype(np.int8), 0])).reshape(-1, 2) if v[1] - v[0] >= 2]
    out = np.zeros_like(S); top = int(belly - 0.12 * leg); last = None; wide = []
    for y in range(top, S.shape[0]):
        r = edges(y)
        if last is None:
            r = r[:1] if len(r) > 1 and r[0][1] < mid else []
        else:
            if y <= belly and len(r) < 2:
                return np.zeros_like(S)
            r = [v for v in r if v[0] < last[1] and v[1] > last[0]]
        if len(r) != 1:
            break
        a, b = r[0]; wide.append(b - a)
        if wide[-1] > 1.8 * wide[0] or wide[-1] > 1.25 * wide[max(0, len(wide) - 7)] + 2 or b > (last or r[0])[1] + 3:
            break
        last = r[0]; out[y, a:b] = True
    ys = np.nonzero(out.any(axis=1))[0]
    return out if len(ys) and top + 0.12 * leg < ys.max() < belly + 0.92 * leg else np.zeros_like(S)


def judge(frames, stride, facing="right", paws=None):
    """frames: list of RGBA arrays of one size; stride: pixels of ground per cycle, in the same pixels;
    paws: {"fore"/"hind": [per frame {"near": [x, y], "far": [x, y]}]} in the pixels of the frames turned to face right;
    "tail", if the pet has a feathered one: where it hangs and how bright the drawing is there (gait.tail_sample)."""
    hang = (paws or {}).get("tail"); paws = {w: paws[w] for w in ("fore", "hind")} if paws else None
    n = len(frames)
    F = np.stack([premul(f if facing == "right" else f[:, ::-1]) for f in frames])
    seen = np.max(F[..., 3], axis=0) > 128
    ys, xs = np.nonzero(seen); left, top = xs.min(), ys.min(); F = F[:, top:ys.max() + 1, left:xs.max() + 1]
    s = 300.0 / np.sqrt(np.median((F[..., 3] > 128).sum((1, 2))))
    F = np.stack([nd.zoom(f, (s, s, 1), order=1) for f in F]); stride = stride * s
    A = F[..., 3] > 128; H, W = A.shape[1:]; occ = A.mean(axis=0)
    body = [c for c in range(W) if (occ[:, c] >= 0.99).sum() > 0.15 * H]; b0, b1 = body[0], body[-1]; span = b1 - b0
    low = [np.nonzero(occ[:, c] >= 0.99)[0].max() for c in range(b0 + int(.35 * span), b0 + int(.7 * span)) if (occ[:, c] >= .99).any()]
    belly = float(np.median(low))
    foot = np.array([np.nonzero(a.sum(axis=1) >= 3)[0].max() for a in A]); g = float(np.median(foot)) + 1; leg = g - belly
    m, bad, slight = {}, [], []

    def fault(name, text, at=(), who=()):
        bad.append(dict(check=name, text=text, frames=sorted(set(int(i) for i in at)), why=WHY.get(name, ""), where=list(who)))

    # legs: change between neighbours, and half a stride apart
    below = np.zeros((H, W), bool); below[int(belly) + 4:] = True
    area = A[:, below].sum() / n
    diff = lambda i, j: float(np.abs(F[i] - F[j]).mean(-1)[below].sum() / area)
    adj = np.array([diff(i, (i + 1) % n) for i in range(n)]); half = np.array([diff(i, (i + n // 2) % n) for i in range(n // 2)])
    m["full_cycle"] = round(float(half.mean() / max(adj.mean(), 1e-6)), 2)
    if m["full_cycle"] < LIMIT["full_cycle"]:
        fault("full_cycle", f"half a stride later the legs are the same picture again ({m['full_cycle']}, at least {LIMIT['full_cycle']})")
    med = float(np.median(adj)); m["even_max"], m["even_spread"] = round(float(adj.max() / med), 2), round(float(adj.std() / adj.mean()), 2)
    if m["even_max"] > LIMIT["even_max"] or m["even_spread"] > LIMIT["even_spread"]:
        fault("even", f"leg change per frame up to {m['even_max']} times the usual (limit {LIMIT['even_max']}), spread {m['even_spread']} (limit {LIMIT['even_spread']})",
              [i for i in range(n) if adj[i] > 1.35 * med or adj[i] < 0.6 * med])

    # paws on the ground
    dev = foot + 1 - g; m["ground"] = round(float(np.abs(dev).max()), 1)
    if m["ground"] > LIMIT["ground"]:
        fault("ground", f"lowest paw up to {m['ground']} px off the common ground line (limit {LIMIT['ground']})", np.nonzero(np.abs(dev) > LIMIT["ground"])[0])
    step = stride / n; con = [runs(a[int(g - 6):int(g)].any(axis=0), 8) for a in A]; err = []
    for i in range(n):
        for x, _ in con[i]:
            if con[(i + 1) % n]:
                e = min(((q - x) + step for q, _ in con[(i + 1) % n]), key=abs)
                if abs(e) < 1.6 * step:                 # further away it is another paw: this one has lifted
                    err.append((e / step, i))
    if err:
        e = np.array([v for v, _ in err]); m["slide_rms"], m["slide_max"] = round(float(np.sqrt((e ** 2).mean())), 2), round(float(np.abs(e).max()), 2)
        if m["slide_rms"] > LIMIT["slide_rms"] or m["slide_max"] > LIMIT["slide_max"]:
            fault("slide", f"standing paws stray from an even step by {m['slide_rms']} on average and {m['slide_max']} at worst (limits {LIMIT['slide_rms']}, {LIMIT['slide_max']})",
                  [i for v, i in err if abs(v) > 0.4])
    else:
        fault("slide", "no paw on the ground line found")

    # leftovers and the number of legs
    S = occ >= 0.9; ys, _ = np.nonzero(S & ~hanging_tail(S, belly, leg, b0 + 0.35 * span)); m["left_behind"] = round(float((ys.max() - belly) / leg), 2)
    if m["left_behind"] > LIMIT["left_behind"]:
        fault("left_behind", f"a part that never moves reaches {m['left_behind']:.0%} of the way down to the ground (limit {LIMIT['left_behind']:.0%}; a tail that hangs behind the pet is not counted)", range(n))
    still = nd.binary_dilation(occ >= 0.95, iterations=3); still[:int(belly)] = False
    rows = [int(belly + q * leg) for q in (0.72, 0.78, 0.84)]      # below most tails
    # a tail sways, but it is behind the body in most frames; a leg is at any one place less than half the time
    tail = nd.binary_dilation(occ >= 0.6, iterations=5); tail[:, b0 + int(0.12 * span):] = False

    def limbs(i, y):
        lab, k = nd.label(A[i][y] & ~still[y]); own = [lab == q for q in range(1, k + 1)]
        return sum(c.sum() >= 8 and (c & tail[y]).sum() < 0.35 * c.sum() for c in own)
    count = [int(np.median([limbs(i, y) for y in rows])) for i in range(n)]
    m["legs"] = max(count)
    if m["legs"] > LIMIT["legs"]:
        fault("legs", f"up to {m['legs']} legs", [i for i in range(n) if count[i] > LIMIT["legs"]])

    # pieces that hang in the air, attached to nothing
    big = []
    for i in range(n):
        lab, k = nd.label(A[i], np.ones((3, 3))); z = sorted((int(v) for v in np.bincount(lab.ravel())[1:]), reverse=True)
        big.append(z[1] if len(z) > 1 else 0)
    m["loose"] = max(big)
    if m["loose"] > LIMIT["loose"]:
        fault("loose", f"a loose piece of {m['loose']} px beside the pet (limit {LIMIT['loose']})", [i for i in range(n) if big[i] > LIMIT["loose"]])

    # a drawing that was pulled out of shape
    z = [streaks(f, belly - 0.3 * leg) for f in F]; m["stretched"] = round(max(v for v, _ in z), 1); over = [i for i in range(n) if z[i][0] > LIMIT["stretched"]]
    if over:
        fault("stretched", f"a leg is a smear of streaks, size {m['stretched']} (limit {LIMIT['stretched']})", over,
              [[i, "fore" if z[i][1] > (b0 + b1) / 2 else "hind", round(z[i][0] / LIMIT["stretched"], 3)] for i in over])

    # does the body move
    G = F[..., :3].mean(-1) + (255 - F[..., 3]) * 0.4; whole = A.all(axis=0)
    for name, q in (("croup", .12), ("withers", .78)):
        c = int(b0 + q * span); t = follow(G[0], G, np.nonzero(whole[:, c])[0].min() + 26, c); m["body_" + name] = round(float(np.ptp(t[:, 0])), 1)
    ys, xs = np.nonzero(A[0]); front = (xs > np.percentile(xs, 93)) & (ys < H / 2)
    if front.any():
        t = follow(G[0], G, np.median(ys[front]), np.median(xs[front]), 22); m["body_head"] = round(float(np.ptp(t[:, 0])), 1)
    stiff = [k for k in ("body_withers", "body_croup", "body_head") if m.get(k, 99) < LIMIT[k]]
    if stiff:
        fault("body", "hardly moves over the stride: " + ", ".join(f"{k[5:]} {m[k]} px (at least {LIMIT[k]})" for k in stiff), range(n))

    # leg thickness, only where all four legs stand apart in both frames
    look = []; y0, y1 = int(belly + .42 * leg), int(g - .14 * leg); T = []
    for i in range(n):
        D = nd.distance_transform_edt(A[i])[y0:y1]; lab, k = nd.label(A[i][y0:y1] & ~still[y0:y1]); t = []
        for q in range(1, k + 1):
            c = lab == q; rr = np.nonzero(c.any(axis=1))[0]
            if c.sum() > .04 * leg * leg and len(rr) > .6 * (y1 - y0):
                t.append((float(np.nonzero(c)[1].mean()), float(np.median([2 * D[r][c[r]].max() for r in rr]))))
        T.append(sorted(t))
    worst = 1.0
    for i in range(n):
        a, b = T[i], T[(i + 1) % n]
        if len(a) == len(b) == 4:
            for (_, u), (_, v) in zip(a, b):
                r = max(u, v) / min(u, v); worst = max(worst, r)
                if r > LIMIT["thickness"]:
                    look.append(i)
    m["thickness"] = round(worst, 2)
    warn = [f"a leg changes thickness by {worst:.2f} times between two frames: look at {sorted(set(look))}"] if look else []

    # one standing leg at a time: width, shade, joint
    turns = lambda a, b, c: min(abs(b - a), abs(c - b)) if (b - a) * (c - b) < 0 else 0.0
    found = {k: [] for k in ("paw_width", "leg_width", "tone", "heel", "swing", "lifted_size", "paw_turn", "shank_turn", "landing", "torn_leg", "no_paw", "flat_paw")}
    name = lambda S: "hind" if S[0]["hind"] else "fore"; joined = set()
    for S in limb.standing(F, int(g), leg, step, b0, b1):
        # a paw gets shorter when its heel comes up: near the end of the step, for good, and the shank stays as wide as it was
        up = {b["frame"] for k, (a, b) in enumerate(zip(S, S[1:]), 1) if k >= len(S) - 4 and b["paw"] < a["paw"] and all(d["paw"] <= 1.1 * b["paw"] for d in S[k:])
              and a["shank"] and b["shank"] and max(a["shank"], b["shank"]) < 1.25 * min(a["shank"], b["shank"])}
        S = S[:-2]; tex = float(np.median([d["texture"] for d in S]))          # in the last two the heel is already up
        thick = float(np.median([d["toe"] for d in S]))
        found["flat_paw"] += [(thick / max(d["toe"], 1.0), d["frame"], name(S)) for d in S if thick > 0]
        for a, b in zip(S, S[1:]):
            if not (a["alone"] and b["alone"] and (b["frame"] - a["frame"]) % n == 1):
                continue
            if a["clear"] and b["clear"]:
                found["tone"].append((abs(a["tone"] - b["tone"]) / tex, b["frame"], name(S)))
            if min(a["runs"], b["runs"]) >= 2:                                 # the legs of the pair stand apart
                if b["frame"] not in up:
                    found["paw_width"].append((max(a["paw"], b["paw"]) / min(a["paw"], b["paw"]), b["frame"], name(S)))
                for k in ("shank", "upper"):
                    if a[k] and b[k]:
                        thick, thin = (a, b) if a[k] > b[k] else (b, a); r = thick[k] / thin[k]
                        # at this height there is one piece fewer in the wider frame than in the other: the other leg of the pair lies against
                        # this one there (it comes out from behind it, or goes in), and what was read is the two together, not a leg grown wide
                        if r > LIMIT["leg_width"] and thick["parts"][k] < thin["parts"][k]:
                            joined.add((thick["frame"], name(S)))
                        else:
                            found["leg_width"].append((r, b["frame"], name(S)))
        for a, b, c in zip(S, S[1:], S[2:]):
            if all(d["alone"] and d["heel"] is not None for d in (a, b, c)):
                found["heel"].append((turns(a["heel"], b["heel"], c["heel"]), b["frame"], name(S)))

    m["width_not_read"] = [f"{w} at {i}" for i, w in sorted(joined)]
    if joined:
        warn.append("leg width not read, the other leg of the pair lies against the standing one: " + ", ".join(m["width_not_read"])
                    + ": look at these frames at real size, whether a leg is thicker there or there is a leg too many")
    if hang:                                             # the tail against the drawing it comes from
        yy, xx = np.mgrid[0:H, 0:W]; r = hang["r"] * s; lum = []
        on = np.any([(yy - (y - top) * s) ** 2 + (xx - (x - left) * s) ** 2 <= r * r for x, y in hang["line"]], axis=0)
        for f in F:
            q = on & (f[..., 3] >= 240)
            if q.sum() > 0.4 * on.sum():
                lum.append(float(f[..., :3].mean(-1)[q].mean()))
        if len(lum) >= n // 3:
            m["tail_shade"] = round(float(np.median(lum)) / hang["drawn"] - 1, 2)
            if abs(m["tail_shade"]) > LIMIT["tail_shade"]:
                fault("tail_shade", f"the tail is {abs(m['tail_shade']):.0%} {'darker' if m['tail_shade'] < 0 else 'lighter'} than in the drawing (limit {LIMIT['tail_shade']:.0%})", range(n))
    # the lifted legs, from the builder's paw positions
    if paws:
        P = {w: [{q: ((x - left) * s, (y - top) * s) for q, (x, y) in f.items()} for f in paws[w]] for w in paws}
        found["torn_leg"] = limb.torn(A, P, g, leg, ([((x - left) * s, (y - top) * s) for x, y in hang["line"]], 0.13 * leg) if hang else None); hidden = limb.covered(P, leg, count)
        yy, xx = np.mgrid[0:H, 0:W]; r = 0.035 * float(np.median([np.ptp(np.nonzero(a.any(axis=1))[0]) for a in A]))
        for w in P:
            for i, f in enumerate(P[w]):
                for q, (x, y) in f.items():
                    d = (xx - x) ** 2 + (yy - y + r) ** 2 <= r * r
                    if d.any():
                        found["no_paw"].append((1.0 - float(A[i][d].mean()), i, f"{q} {w}"))
        found["paw_shade"] = paw_shades(F, P, float(np.median([np.ptp(np.nonzero(a.any(axis=1))[0]) for a in A])))
        m["not_measured"] = [f"{w} at {i}" for i, w in sorted(hidden)]
        if hidden:
            warn.append("not measured, right behind the near leg: " + ", ".join(m["not_measured"]) + ": look whether the paw is really covered there")
        for (w, q), row in limb.lifted(A, P, g, leg, hidden).items():
            who = f"{q} {w}"; have = [r for r in row if r]; up = [(g - P[w][i][q][1]) / leg for i in range(n)]
            usual = {k: float(np.median([r[k] for r in have])) for k in ("paw", "shank")}
            v = np.array([P[w][(i + 1) % n][q][0] - P[w][i][q][0] for i in range(n)]) / step
            for i in range(n):
                j = (i + 1) % n
                # a paw that cannot be seen in one frame is left out there; its neighbours are held against the frame beyond
                h, k = (i - 2 if ((i - 1) % n, who) in hidden else i - 1), ((i + 2) % n if (j, who) in hidden else j)
                a, b, c = row[h], row[i], row[k]
                if b and b["up"] > 0.06 and b["apart"] > 0.2:
                    found["lifted_size"].append((min(b["paw"] / usual["paw"], b["shank"] / usual["shank"]), i, who))
                if a and b and c:
                    for k in ("paw_turn", "shank_turn"):
                        t = np.degrees(np.unwrap(np.radians([a[k], b[k], c[k]]))); found[k].append((float(turns(*t)), i, who))
                if v[i - 1] > 1 and v[(j + 1) % n] > 1 and up[i] > 0.03 and up[j] > 0.03 and max(v[i], v[j]) > 1.5:
                    found["swing"].append((float(max(v[i], v[j]) / max(min(v[i], v[j]), 0.1)), i, who))
                if w == "hind" and up[i - 1] > 0.02 >= up[i] and a and b:
                    found["landing"].append((abs((b["shank_turn"] - a["shank_turn"] + 180) % 360 - 180), i, who))
    say = dict(paw_width="a standing paw is {v} times as wide as in the next frame", leg_width="a standing leg is {v} times as wide as in the next frame",
               tone="a standing leg changes shade by {v} times its own texture", heel="hock or wrist jumps {v}% of the leg and back",
               paw_shade="a white paw changes colour by {v} from one frame to the next",
               swing="a swinging paw is {v} times as fast as in the next frame", lifted_size="a lifted leg is {v} times its usual size",
               torn_leg="a lifted leg is torn, a piece of size {v} hangs on by a thread",
               flat_paw="the toes of a standing paw are {v} times thinner than in the other frames",
               no_paw="a leg ends without a paw: {v} of the place is empty",
               paw_turn="a paw turns {v} degrees and straight back", shank_turn="a shank turns {v} degrees and straight back",
               landing="a hind shank turns {v} degrees in the frame where it lands")
    for k, z in found.items():
        if not z:
            continue
        m[k] = round(float(max(z)[0]), 1 if LIMIT[k] > 4 else 2); over = [t for t in z if t[0] > LIMIT[k]]
        if over:
            text = say[k].format(v=m[k]) + f" (limit {LIMIT[k]}): " + ", ".join(sorted({f"{w} at {i}" for _, i, w in over}))
            if k == "landing":
                warn.append(text)
            else:
                fault(k if k != "paw_width" else "leg_width", text, [i for _, i, _ in over], [[int(i), w, round(float(v / LIMIT[k]), 3)] for v, i, w in over])
                if max(over)[0] <= LIMIT[k] * (SLIGHT if k in ONE_LEG else 1):
                    slight.append(bad.pop())
    if len({i for f in slight for i in f["frames"]}) > SLIGHT_FRAMES:      # a little, but again and again
        bad, slight = bad + slight, []
    c = spot_change(F, A, belly); m["spots"] = round(max(c), 1)
    if m["spots"] > LIMIT["spots"]:
        warn.append(f"a patch of the coat changes shape: look at the body in frames {sorted({j for i in range(n) if c[i] > LIMIT['spots'] for j in (i, (i + 1) % n)})}")
    m["paws_known"] = bool(paws)
    return dict(ok=not bad, measured=m, faults=bad, must_look=slight, look_at=warn)


def from_pack(d):
    m = json.load(open(os.path.join(d, "pet.json")))
    for r in m["rows"]:
        if not r["state"].startswith("running-"):
            continue
        big = r.get("sheet2x") or (m.get("spritesheet2xPath") if not r.get("sheet") else None)
        im = Image.open(os.path.join(d, big or r.get("sheet") or m["spritesheetPath"])).convert("RGBA"); k = 2 if big else 1
        w, h = [int(v * k) for v in (r.get("cell") or m["cell"])]; cols = r.get("columns") or m["columns"]; top = r.get("row", 0)
        F = [np.asarray(im.crop((i % cols * w, (top + i // cols) * h, (i % cols + 1) * w, (top + i // cols + 1) * h))) for i in range(r["frames"])]
        q = os.path.join(d, "quality.json"); paws = json.load(open(q)).get("paws", {}).get(r["state"]) if os.path.exists(q) else None
        yield r["state"], F, k * r.get("stridePx", 0), r.get("facing") or r["state"].split("-")[1], paws


def from_folder(d):
    m = json.load(open(os.path.join(d, "meta.json")))
    yield "walk", [np.asarray(Image.open(p).convert("RGBA")) for p in sorted(glob.glob(os.path.join(d, "[0-9]*.png")))], m["stride_px"], m.get("facing", "right"), m.get("paws")


def sheet(F, path, bad, cols=4, width=640):
    """Every frame, large, in order; frames named by a fault have a red number."""
    al = np.max([f[..., 3] for f in F], axis=0); ys, xs = np.nonzero(al > 24)
    box = (xs.min(), ys.min(), xs.max() + 1, ys.max() + 1); h = round((box[3] - box[1]) * width / (box[2] - box[0]))
    o = Image.new("RGB", (cols * width, -(-len(F) // cols) * (h + 34)), (118, 138, 168)); d = ImageDraw.Draw(o)
    for i, f in enumerate(F):
        im = Image.fromarray(f).crop(box).resize((width, h), Image.LANCZOS); x, y = i % cols * width, i // cols * (h + 34)
        o.paste(im, (x, y + 28), im); d.text((x + 8, y + 6), f"frame {i}", fill=(255, 60, 60) if i in bad else (255, 255, 255))
    o.save(path, quality=90)


def check(d):
    """[(state, result, frames)] for a pack or a frames folder."""
    src = from_pack if os.path.exists(os.path.join(d, "pet.json")) else from_folder
    return [(st, judge(F, L, face, paws), F) for st, F, L, face, paws in src(d)]


if __name__ == "__main__":
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("dir"); ap.add_argument("--sheet"); ap.add_argument("--json", action="store_true"); a = ap.parse_args()
    res = check(a.dir)
    if not res:
        print("no walk in here"); sys.exit(2)
    for st, r, F in res:
        if a.sheet:
            p, e = os.path.splitext(a.sheet); sheet(F, p + ("-" + st if len(res) > 1 else "") + (e or ".jpg"), {i for b in r["faults"] for i in b["frames"] if len(b["frames"]) < len(F)})
        if not a.json:
            print(f"{st}: {'PASS' if r['ok'] else 'FAIL'}  {r['measured']}")
            for b in r["faults"]:
                print(f"  - {b['check']}: {b['text']}" + (f"; frames {b['frames']}" if 0 < len(b["frames"]) < len(F) else "") + f"\n      {b['why']}")
            for b in r["must_look"]:
                print(f"  ! only a little over: {b['check']}: {b['text']}\n      the reviewer has to judge these frames at the size of the desktop")
            for w in r["look_at"]:
                print("  ? " + w)
    if a.json:
        print(json.dumps({st: r for st, r, _ in res}, ensure_ascii=False, indent=1))
    sys.exit(0 if all(r["ok"] for _, r, _ in res) else 1)
