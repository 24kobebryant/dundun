"""Is the leg that counts as the near one drawn as the near one?  An image model sometimes draws the other leg in front than the prompt
asked for.  Taken as told, the walk then shows the inside of a leg for some frames where the outside belongs: no stripes, another shade.

doubts(labels, names, bank, facing): the drawings in which the two legs of a pair look the other way round than in the rest: the coat of the
leg (its markings, its brightness) of each paw is compared with what near and far legs look like in most drawings.  Only a hint: eyes decide.
out_of_order(labels, names, facing): the drawings whose near leg is in front (or behind) while in the drawings just before and after it in the
same grid it is the other way round: a pair does not change places for one drawing.
unclear(marks, labels, names): what is wrong with the paw marks themselves, in words that say which drawing and what to write.
"""
import os
import numpy as np
from PIL import Image
from scipy import ndimage
import gait


def coat(a, lum, fine, x, y, up=60, wide=42):
    """(brightness, how marked) of the leg above a paw; None when it cannot be told apart from what is next to it."""
    x = int(round(x)); al = a[..., 3] > 128; got = []
    for yy in range(int(y) - 8, max(1, int(y) - up), -1):
        near = [q for q in range(max(1, x - 6), min(al.shape[1] - 1, x + 7)) if al[yy, q]]
        if not near:
            break
        l = r = min(near, key=lambda q: abs(q - x))
        while l > 0 and al[yy, l - 1]:
            l -= 1
        while r < al.shape[1] - 1 and al[yy, r + 1]:
            r += 1
        if r - l > wide:
            break
        x = (l + r) // 2; got.append((lum[yy, l + 2:r - 1], fine[yy, l + 2:r - 1]))
    if sum(len(g[0]) for g in got) < 150:
        return None
    return np.array([np.log(max(floor, np.concatenate([g[k] for g in got]).mean())) for k, floor in ((0, 8.0), (1, 2.0))])


def root(a, fine, x, y, size=14):
    """(column, row, how marked) where the leg above a paw runs into the body: the near leg's thigh or shoulder carries the markings of the
    flank, a far leg comes out from behind the belly."""
    al = a[..., 3] > 128; x = int(round(x))
    for yy in range(int(y) - 8, size, -1):
        near = [q for q in range(max(1, x - 6), min(al.shape[1] - 1, x + 7)) if al[yy, q]]
        if not near:
            return None
        l = r = min(near, key=lambda q: abs(q - x))
        while l > 0 and al[yy, l - 1]:
            l -= 1
        while r < al.shape[1] - 1 and al[yy, r + 1]:
            r += 1
        if r - l > 75:
            return x, yy, float(np.log(max(2.0, fine[yy - size:yy + size, max(0, x - size - 2):x + size + 2].mean())))
        x = (l + r) // 2


def belly_line(a, lum, v):
    """(row, how light the lower edge of the belly is, how light the flank above it) between the front and the hind legs; None without a light belly."""
    al = a[..., 3] > 128; f, h = ([p[0] for p in v.get(w) or []] for w in ("fore", "hind"))
    if not f or not h:
        return None
    lo, hi = (max(h), min(f)) if max(h) < min(f) else (max(f), min(h))
    xs = [x for x in range(int(lo + .15 * (hi - lo)), int(hi - .15 * (hi - lo))) if al[:, x].any()]
    if len(xs) < 8:
        return None
    low = np.array([len(al) - 1 - int(np.argmax(al[::-1, x])) for x in xs]); y = int(np.percentile(low, 20)); xs = [x for x, b in zip(xs, low) if abs(b - y) <= 6]
    if y < 60 or not xs:
        return None
    band, flank = float(np.median([lum[y - 7:y - 1, x].max() for x in xs])), float(np.median(lum[y - 50:y - 22, xs[0]:xs[-1] + 1]))
    return (y, band, flank) if band - flank > 35 else None


def under_belly(a, lum, line, x, y, side, half=8, edge=26):
    """(column, 0 to 1) where the leg above a paw meets the line of the belly: near 1 the light edge of the belly runs across it, so the leg comes out from behind
    the body; near 0 leg and flank are one.  Where the two legs have grown together below that line, the leg is followed along its outer edge
    (side: 1 it is the right one of the two, -1 the left one)."""
    al = a[..., 3] > 128; wide = al.shape[1]; at, track, broad = float(x), [], 0.0; yb, band, flank = line; last = None
    for yy in range(int(y) - 8, yb + 3, -1):
        c = int(round(at)); near = [q for q in range(max(1, c - 6), min(wide - 1, c + 7)) if al[yy, q]]
        if not near:
            return None
        l = r = min(near, key=lambda q: abs(q - c))
        while l > 0 and al[yy, l - 1]:
            l -= 1
        while r < wide - 1 and al[yy, r + 1]:
            r += 1
        if last is None and r - l <= 62:
            at = (l + r) / 2; track.append((yy, at, r - l)); continue
        if len(track) < 14:
            return None
        if last is None:
            broad = float(np.median([t[2] for t in track[-14:]])); last = r if side > 0 else l
        now = r if side > 0 else l
        if abs(now - last) > 12:                         # here the belly begins
            break
        last = now; at = now - side * broad / 2
    c = int(round(at))
    if c - edge < 0 or c + edge >= wide or not al[yb - 10, c - edge:c + edge + 1].all():      # at the chest or the rump there is no belly
        return None
    part = (slice(yb - 18, yb + 5), slice(c - half, c + half + 1)); m = al[part]
    row = ndimage.uniform_filter1d((lum[part] * m).sum(1) / np.maximum(m.sum(1), 1), 3); under = [lum[yy, int(x0) - 5:int(x0) + 6].mean() for yy, x0, _ in track if yb + 6 <= yy <= yb + 45]
    if not under or np.median(under) - flank > 0.45 * (band - flank):      # a leg as light as the belly: no line can be seen on it
        return None
    return c, float((row.max() - flank) / (band - flank))


def doubts(labels, names, bank, facing):
    rows, top, behind = [], [], []
    for i, nm in enumerate(names):
        a = np.asarray(Image.open(os.path.join(bank, f"{i:02d}.png")).convert("RGBA")); lum = a[..., :3] @ np.array([.299, .587, .114]); fine = np.abs(lum - ndimage.gaussian_filter(lum, 4))
        for w in ("fore", "hind"):
            ps = labels[nm].get(w) or []; spec = (labels[nm].get("near") or {}).get(w)
            if len(ps) != 2 or not spec:
                continue
            ps = sorted(ps, key=lambda p: p[0], reverse=facing == "right")
            try:
                k = gait.near_index([dict(planted=p[2] == "p") for p in ps], spec)
            except (ValueError, KeyError):
                continue
            line = belly_line(a, lum, labels[nm]); n, f = (under_belly(a, lum, line, *q[:2], 1 if q[0] > o[0] else -1) if line else None for q, o in ((ps[k], ps[1 - k]), (ps[1 - k], ps[k])))
            if n and n[1] >= 0.6 and (not f or f[1] < 0.45 and abs(n[0] - f[0]) > 15):
                behind.append((nm, w))
            n, f = coat(a, lum, fine, *ps[k][:2]), coat(a, lum, fine, *ps[1 - k][:2])
            if n is not None and f is not None:
                rows.append((nm, w, n - f))
            n, f = root(a, fine, *ps[k][:2]), root(a, fine, *ps[1 - k][:2])
            other = labels[nm].get("hind" if w == "fore" else "fore") or []
            touch = any(np.hypot(p[0] - q[0], p[1] - q[1]) < 35 for p in ps for q in other)      # a front and a hind paw in one: the way up may be the other leg
            if n and f and not touch and abs(n[0] - f[0]) > 20:        # nearer together the legs cross, and it is one and the same place
                top.append((nm, w, n[2] - f[2]))
    out = [dict(drawing=nm, pair=w, why=f"the light edge of the belly runs across the top of the {w} leg that counts as the near one: it comes out from behind the body") for nm, w in behind]
    for w in ("fore", "hind"):
        r = [x for x in rows if x[1] == w]
        if len(r) < 12:
            continue
        for k, what in ((0, "brighter"), (1, "more marked")):
            usual = float(np.median([x[2][k] for x in r]))
            if abs(usual) < 0.25:                        # near and far legs look alike in this respect
                continue
            for nm, _, d in r:
                if d[k] / usual < -0.6 and not any(o["drawing"] == nm and o["pair"] == w for o in out):
                    out.append(dict(drawing=nm, pair=w, why=f"in most drawings the near {w} leg is {what if usual > 0 else what.replace('brighter', 'darker').replace('more', 'less')} than the far one; here it is the other way round"))
        r = [x for x in top if x[1] == w]; usual = float(np.median([x[2] for x in r])) if len(r) >= 12 else 0.0
        if usual > 0.25:
            for nm, _, d in r:
                if d / usual < -0.3 and not any(o["drawing"] == nm and o["pair"] == w for o in out):
                    out.append(dict(drawing=nm, pair=w, why=f"the markings of the flank run on into the other {w} leg: that one lies on top of the body, this one comes out from behind the belly"))
    return out


def _near_first(v, w, facing):
    """1 when the near paw of the pair is the front one, 0 when it is the back one, None when the marks do not say; and how far apart they are."""
    ps = v.get(w) or []; spec = (v.get("near") or {}).get(w)
    if len(ps) != 2 or not spec:
        return None, 0.0
    ps = sorted(ps, key=lambda p: p[0], reverse=facing == "right")
    try:
        return int(gait.near_index([dict(planted=p[2] == "p") for p in ps], spec) == 0), abs(ps[0][0] - ps[1][0])
    except ValueError:
        return None, 0.0


def out_of_order(labels, names, facing):
    out = []
    for w in ("fore", "hind"):
        got = {nm: _near_first(labels[nm], w, facing) for nm in names}
        wide = max((d for _, d in got.values()), default=0.0)
        for nm in names:
            me, apart = got[nm]
            if me is None or apart < 0.35 * wide:        # where the legs pass each other they do change places
                continue
            by = [got[q] for q in (f"{nm[0]}{int(nm[1:]) + k}" for k in (-1, 1)) if q in got]
            by = [v for v, d in by if v is not None and d >= 0.35 * wide]
            if by and all(v != me for v in by):
                out.append(dict(drawing=nm, pair=w, why=f"here the near {w} leg is the {'front' if me else 'back'} one of the two, in the drawing{'s' if len(by) > 1 else ''} next to it in the same grid it is the "
                                                        f"{'back' if me else 'front'} one. A pair does not change places from one drawing to the next: a mark is wrong, or the image model swapped the legs here"))
    return out


def unclear(marks, labels, names):
    out = []; say = lambda nm, w, why, do: out.append(dict(drawing=nm, pair=w, wrong=why, write=do))
    for nm in names:
        for w in ("fore", "hind"):
            ps = marks[nm].get(w)
            if ps is None:
                say(nm, w, f'there is no "{w}"', f'"{w}": the two paws of the pair, or [] when they cannot be seen'); continue
            if not all(isinstance(p, list) and len(p) == 3 and all(isinstance(c, (int, float)) for c in p[:2]) and p[2] in ("p", "a") for p in ps):
                say(nm, w, f"a paw is not [x, y, \"p\"] or [x, y, \"a\"]: {ps}", '[column, row, "p"] for a paw on the ground, "a" for one in the air'); continue
            if len(ps) == 1:
                say(nm, w, "only one paw is marked, and a pair with one paw is not used", "the other one too, also when only a strip of it shows beside the leg in front of it; or [] when nothing of it can be seen"); continue
            if len(ps) > 2:
                say(nm, w, f"{len(ps)} paws in one pair", "the two that are paws; leave hock, wrist and tail out"); continue
            spec = labels[nm]["near"].get(w)
            if spec not in (None, "front", "back", "air", "ground"):
                say(nm, w, f'"near" is {spec!r}', f'"near": {{"{w}": "front"}} or "back", "air", "ground"')
            elif spec in ("air", "ground") and len(ps) == 2 and ps[0][2] == ps[1][2]:
                own = w in (marks[nm].get("near") or {})
                say(nm, w, f"the near leg is given as the one {'in the air' if spec == 'air' else 'on the ground'} ({'in paws.json' if own else 'from the prompt of the grid'}), but both paws are marked as {'standing' if ps[0][2] == 'p' else 'lifted'}",
                    f'are both marks right, say which one is the near leg by its place: "near": {{"{w}": "front"}} (towards the head) or {{"{w}": "back"}}; if not, correct the "p" or "a"')
    for w in ("fore", "hind"):
        k = sum(p[2] == "p" for nm in names for p in marks[nm].get(w) or [] if len(p) == 3)
        if k < 6 and not out:
            say("all", w, f"only {k} standing {w} paws are marked in all drawings: the length of a step cannot be measured", 'mark every paw that carries weight "p"')
    return out


def whole_grids(odd, labels, names):
    """When two drawings of a grid are in doubt, the other six are too: the image model swaps the legs of a grid more often than those of one drawing."""
    out = list(odd)
    for w in ("fore", "hind"):
        for L in sorted({d["drawing"][0] for d in odd}):
            of = [d["drawing"] for d in odd if d["drawing"][0] == L and d["pair"] == w]
            if len(of) >= 2:
                out += [dict(drawing=nm, pair=w, why=f"the same grid as {of[0]} and {of[1]}") for nm in names if nm[0] == L and nm not in of and len(labels[nm].get(w) or []) == 2 and labels[nm]["near"].get(w)]
    return sorted(out, key=lambda d: (names.index(d["drawing"]), d["pair"]))


def picture(odd, labels, names, bank, facing, path, scale=2, cols=4):
    """The questioned drawings enlarged, from the flank down to the paws, a ring around the paw that counts as the near one now."""
    from PIL import ImageDraw
    tiles = []
    for d in odd:
        im = Image.open(os.path.join(bank, f"{names.index(d['drawing']):02d}.png")).convert("RGBA"); ps = sorted(labels[d["drawing"]][d["pair"]], key=lambda p: p[0], reverse=facing == "right")
        k = 0 if _near_first(labels[d["drawing"]], d["pair"], facing)[0] else 1; mid = (ps[0][0] + ps[1][0]) / 2; y1 = min(im.height, int(max(p[1] for p in ps)) + 14); box = (int(mid) - 105, y1 - 170, int(mid) + 105, y1)
        t = Image.new("RGB", (210 * scale, 170 * scale), (120, 140, 170)); c = im.crop(box).resize(t.size, 3); t.paste(c, (0, 0), c); D = ImageDraw.Draw(t); x, y = ((ps[k][0] - box[0]) * scale, (ps[k][1] - 6 - box[1]) * scale)
        D.ellipse([x - 30, y - 30, x + 30, y + 30], outline=(255, 60, 60), width=3); D.text((6, 4), f"{d['drawing']} {d['pair']}: ring = counts as the near leg now ({'front' if k == 0 else 'back'})", fill=(255, 255, 255)); tiles.append(t)
    w, h = tiles[0].size; o = Image.new("RGB", (w * min(cols, len(tiles)), h * -(-len(tiles) // cols)))
    for q, t in enumerate(tiles):
        o.paste(t, (q % cols * w, q // cols * h))
    o.save(path, quality=88)
