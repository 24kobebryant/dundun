"""What each leg of a finished walk looks like, frame by frame: width, slant, tone, and where the lifted paws go.
Used by check_walk.py.  Frames are premultiplied RGBA floats facing right, cropped and scaled by check_walk.judge."""
import numpy as np
from PIL import Image
from scipy import ndimage as nd

RING, RINGS, LEG = 8, 11, 160          # a lifted leg is read in rings 8 px apart, on a leg 160 px long
COVERED = 0.05                         # paws of a pair closer together than this share of the leg: the far one is behind the near one


def runs(row, least=8):
    lab, m = nd.label(row)
    return [(float(np.nonzero(lab == k)[0].mean()), int((lab == k).sum())) for k in range(1, m + 1) if (lab == k).sum() >= least]


def _up(solid, x, g, leg):
    """A standing leg from the paw upwards: {row: (left, right)} for as long as it can be followed."""
    lab, _ = nd.label(solid[g - 6:g].any(axis=0))
    q = lab[int(np.clip(round(x), 0, solid.shape[1] - 1))]
    if not q:
        return {}
    p = np.nonzero(lab == q)[0]; left, right = p[0], p[-1]; e = {}
    for y in range(g - 3, int(g - 0.55 * leg), -1):
        r, _ = nd.label(solid[y]); over = [t for t in np.unique(r[left:right + 1]) if t]
        if not over:
            break
        t = max(over, key=lambda t: (r[left:right + 1] == t).sum()); p = np.nonzero(r == t)[0]
        left, right = p[0], p[-1]; e[y] = (left, right)
    return e


def standing(F, g, leg, step, b0, b1):
    """One list per stance: a dict per frame with paw, shank and upper width, heel (hock or wrist against the paw, % of the
    leg), tone and texture.  `alone` is False where another leg stands in front of or behind it: no width can be read there."""
    A = F[..., 3] > 128; n = len(F); con = [runs(a[g - 6:g].any(axis=0)) for a in A]; mid = (b0 + b1) / 2
    follow = {}
    for i in range(n):
        for k, (x, _) in enumerate(con[i]):
            j = (i + 1) % n; z = [(abs(u - x + step), q) for q, (u, _) in enumerate(con[j])]
            if z and min(z)[0] < 1.6 * step:
                follow[i, k] = (j, min(z)[1])
    out = []
    for head in [(i, k) for i in range(n) for k in range(len(con[i])) if (i, k) not in follow.values()]:
        c = [head]
        while c[-1] in follow and len(c) < n:
            c.append(follow[c[-1]])
        if len(c) < 5:
            continue
        S = []
        for i, k in c:
            x = con[i][k][0]; e = _up(A[i], x, g, leg)
            row = lambda a, b: [y for y in e if g - b * leg <= y <= g - a * leg]
            wide = lambda ys: float(np.median([e[y][1] - e[y][0] + 1 for y in ys])) if ys else None
            shank, upper, hock = row(.15, .3), row(.3, .45), row(.32, .38); hind = x < mid
            if len(shank) < .1 * leg:
                continue
            half = slice(0, int(mid)) if hind else slice(int(mid), None); base = (e[g - 3][0] + e[g - 3][1]) / 2 if g - 3 in e else x
            lum = F[i][..., :3].mean(-1) * 255 / np.maximum(F[i][..., 3], 1)
            px = np.concatenate([lum[y, e[y][0] + 2:e[y][1] - 1] for y in shank + upper])
            edge = np.array([e[y][0] for y in sorted(shank + upper)], float)
            toes = [lum[y, e[y][0] + 2:e[y][1] - 1] for y in row(.03, .09)]
            # how thick the toes are, a little behind the front edge of the paw: a paw that was pulled out into a flipper is thin there
            pw = .28 * leg; front = max(e[y][1] for y in e if y >= g - .1 * leg)
            toe = A[i][int(g - .25 * leg):g, max(0, int(front - .4 * pw)):max(1, int(front - .2 * pw))]
            S.append(dict(frame=i, toe=float(np.median(toe.sum(axis=0))) if toe.size else 0.0, toes=float(np.median(np.concatenate(toes))) if toes and sum(map(len, toes)) else None, hind=bool(hind), paw=float(max(e[y][1] - e[y][0] + 1 for y in e if y >= g - .08 * leg)), shank=wide(shank), upper=wide(upper),
                          at_hock=wide(hock), heel=float((np.mean([e[y][0 if hind else 1] for y in hock]) - base) / leg * 100) if hock else None,
                          tone=float(np.median(px)), texture=float(px.std()), rough=float((edge - nd.gaussian_filter1d(edge, 4)).std()),
                          runs=float(np.median([len(runs(A[i][y][half], 3)) for y in shank + upper])),
                          parts={k: float(np.median([len(runs(A[i][y][half], 3)) for y in ys])) if ys else 0.0 for k, ys in (("shank", shank), ("upper", upper), ("at_hock", hock))}))
        for d in S:
            d["alone"] = d["rough"] < 2.0
        # a hanging tail is counted among the legs of its half: apart is what has as many pieces beside each other as in most frames of this stance
        usual = lambda part: max(2.0, float(np.median([part(d) for d in S])))
        apart, most_parts = usual(lambda d: d["runs"]), {k: usual(lambda d: d["parts"][k]) for k in ("upper", "at_hock")}
        for d in S:
            d["clear"] = d["runs"] >= apart
        for key, most in (("shank", 1.3), ("upper", 1.3), ("at_hock", 1.3), ("paw", 1.45)):
            v = [d[key] for d in S if d[key]]
            for d in S:
                # two legs on top of each other look like one wide leg; two that stand apart cannot be the reason
                if d[key] and d[key] > most * np.median(v) and d["runs"] < apart:
                    d["alone"] = False
        for key in ("upper", "at_hock"):                 # paws apart, but further up the other leg lies against this one: only that part cannot be read
            v = [d[key] for d in S if d[key]]
            for d in S:
                if d["alone"] and d[key] and d[key] > 1.3 * np.median(v) and d["parts"][key] < most_parts[key]:
                    d["upper"] = d["heel"] = None
        if len(S) >= 5:
            out.append(S)
    # where another leg lies against this one, what is read is a mixture of the two (a white paw passing in front, say), and says nothing about
    # the shade of this leg.  But a mixture lies between the two: a shade beyond both is this leg's own
    usual = lambda S, key: [float(np.median(v)) for v in ([d[key] for d in S if d["clear"] and d[key] is not None] or [d[key] for d in S if d[key] is not None],) if v]
    for S in out:
        both = usual(S, "tone") + [v for q in out if q is not S and q[0]["hind"] == S[0]["hind"] for v in usual(q, "tone") + usual(q, "toes")]
        room = 0.25 * float(np.median([d["texture"] for d in S]))
        for d in S:
            d["clear"] = d["clear"] or not min(both) - room <= d["tone"] <= max(both) + room
    return out


def _rings(solid, x, y):
    """A lifted leg from its toes upwards: (width, centre) for each ring of equal way from the toes."""
    r = RING * RINGS + 6; y0, x0 = max(0, int(y) - r), max(0, int(x) - r)
    s = solid[y0:int(y) + 30, x0:int(x) + r]; y, x = y - y0, x - x0
    v0, u0 = max(0, int(y) - 14), max(0, int(x) - 22); lab, _ = nd.label(s[v0:int(y) + 12, u0:int(x) + 23])
    ys, xs = np.nonzero(lab)
    if not len(ys):
        return None
    k = int(np.argmin(np.hypot(ys + v0 - y, xs + u0 - x))); ys, xs = np.nonzero(lab == lab[ys[k], xs[k]]); k = int(np.argmax(ys + .3 * xs))
    seen = np.zeros(s.shape, bool); seen[v0 + ys[k], u0 + xs[k]] = True; num = np.where(seen, 0, -1)
    full, cross = np.ones((3, 3)), nd.generate_binary_structure(2, 1)
    for q in range(RING * RINGS):
        more = nd.binary_dilation(seen, structure=full if q % 2 else cross) & s
        num[more & ~seen] = q // RING; seen = more
    out = []
    for q in range(RINGS):
        ys, xs = np.nonzero(num == q)
        out.append((len(ys) / RING / 1.2, np.array([xs.mean(), ys.mean()])) if len(xs) else None)
    return out


def lifted(A, paws, ground, leg, hidden=()):
    """{(pair, side): [per frame None or dict(up, paw, shank, paw_turn, shank_turn)]} from the builder's paw positions.
    Turns are the direction the part points in, going up the leg, in degrees.  None where another leg is in the way,
    and in the frames named in hidden (see covered)."""
    n = len(A); k = LEG / leg
    big = [np.asarray(Image.fromarray((a * 255).astype(np.uint8)).resize((round(a.shape[1] * k), round(a.shape[0] * k)), Image.BILINEAR)) > 128 for a in A]
    turn = lambda a, b: float(np.degrees(np.arctan2(-(b - a)[1], (b - a)[0]))); out = {}
    for pair in paws:
        for side in ("near", "far"):
            R = [_rings(big[i], paws[pair][i][side][0] * k, paws[pair][i][side][1] * k) for i in range(n)]
            R = [r if r and all(r[:7]) else None for r in R]; size = [r and (np.mean([v[0] for v in r[1:3]]), np.mean([v[0] for v in r[3:6]])) for r in R]
            if not any(size):
                continue
            usual = np.median([s for s in size if s], axis=0); row = []
            for i in range(n):
                other = paws[pair][i]["far" if side == "near" else "near"]; me = paws[pair][i][side]
                if (i, f"{side} {pair}") in hidden or R[i] is None or size[i][0] > 1.5 * usual[0] or size[i][1] > 1.5 * usual[1]:
                    row.append(None); continue
                c = [r[1] for r in R[i][:7]]
                row.append(dict(up=(ground - me[1]) / leg, apart=abs(me[0] - other[0]) / leg, paw=float(size[i][0]), shank=float(size[i][1]),
                                paw_turn=turn(c[0], c[2]), shank_turn=turn(c[3], c[6])))
            out[pair, side] = row
    return out


def covered(paws, leg, count):
    """{(frame, "far hind")}: frames in which the lifted far paw of a pair is right behind the standing near leg: what is
    measured at its place there is the near leg.  (A lifted near paw is in front and always seen.)
    count: legs seen per frame.  Where all four can be seen none is hidden, whatever the paw positions say: it is measured."""
    c = {(i, f"far {pair}") for pair in paws for i, p in enumerate(paws[pair])
         if abs(p["far"][0] - p["near"][0]) < COVERED * leg and p["near"][1] - p["far"][1] > COVERED * leg}
    return {(i, w) for i, w in c if count[i] <= 4 - sum(j == i for j, _ in c)}


def torn(A, paws, ground, leg, tail=None):
    """[(size, frame, "near hind")]: the largest piece near a lifted paw that hangs on the pet by a thread only, in thousandths
    of leg length squared.  A whole leg gives 0 (long fur up to 0.6); a leg of which only a scrap of the paw is left gives 6."""
    out = []; r = 0.035 * leg
    for i, a in enumerate(A):
        lab, _ = nd.label(nd.distance_transform_edt(a) > r); body = lab == np.bincount(lab.ravel())[1:].argmax() + 1
        rest, _ = nd.label(a & (nd.distance_transform_edt(~body) > r + 1.5)); yy, xx = np.nonzero(rest); size = np.bincount(rest.ravel())
        for pair in paws:
            for side, (x, y) in paws[pair][i].items():
                if ground - y > 0.05 * leg:
                    at = np.unique(rest[yy, xx][np.hypot(yy - y + 0.05 * leg, xx - x) < 0.13 * leg])
                    out.append((float(max((size[k] for k in at), default=0) / leg ** 2 * 1000), i, f"{side} {pair}"))
    if tail:
        # the lower part of a hind leg whose upper part is missing can still touch the tail: with the tail taken away it hangs on nothing
        (line, r), (H, W) = tail, A[0].shape; line = sorted((y, x) for x, y in line); yy, xx = np.mgrid[0:H, 0:W]
        mid = np.interp(np.arange(H), [y for y, _ in line], [x for _, x in line])[:, None]; tube = np.zeros((H, W), bool)
        for y, x in np.stack([np.interp(np.linspace(0, len(line) - 1, 60), np.arange(len(line)), v) for v in zip(*line)], 1):
            tube |= (yy - y) ** 2 + (xx - x) ** 2 <= r * r
        for i, a in enumerate(A):
            lab, _ = nd.label(a & ~tube); size = np.bincount(lab.ravel()); size[0] = 0; body = int(size.argmax())
            for side, (x, y) in paws["hind"][i].items():
                if ground - y > 0.05 * leg:
                    v = lab[np.hypot(yy - y + 0.05 * leg, xx - x) < 0.13 * leg]; k = int(np.bincount(v[v > 0]).argmax()) if (v > 0).any() else 0
                    at = (lab == k) & (np.hypot(yy - y, xx - x) < 0.45 * leg)            # (the tip of the tail may be part of the same piece)
                    if k and k != body and np.mean((xx > mid)[at]) > 0.8:                # (a paw beyond the tail may be cut off by it)
                        out.append((float(at.sum() / leg ** 2 * 1000), i, f"{side} hind"))
    return out
