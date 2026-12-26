#!/usr/bin/env python3
"""Cut, align, colour-match, smooth and pack every action grid of one pet.

  python3 build.py <work_dir> <out_dir> [--only idle,waving] [--no-walk] [--keep-proc]

--only takes the names the build itself uses: idle waiting running review waving lick pant turn stretch roll failed
jumping walk ("running" is the pet at work, "walk" is the walk).

<work_dir> holds
  pet.json            name, id, species, style, side_facing, optional "dark_coat": true, "mirror": false,
                      optional "units": {"stretch8": 334, ...} (sitting height in that grid's own pixels) to override the estimate
  base-front.png      approved front base (sitting);  base-side.png  approved side base (standing), if side actions exist
  grids/<name>.png    one generated grid per action, named as in references/actions-<species>.json
                      (wave8, waveA8, lick8, lickA8, work8, wait8, review8, idle8, stretch8, roll8, fail8, jump8)
Writes <out_dir>/<id>/pet.json and one sprite sheet (1x and 2x) per action, in the DunDun "deskpets-1" layout,
plus <out_dir>/<id>/build-report.json. Walk rows are added by walk_build (see references/walk.md).
"""
import argparse, json, os, re, shutil, subprocess, sys, tempfile, time, warnings
warnings.filterwarnings("ignore", category=DeprecationWarning)
import numpy as np
from PIL import Image

HERE = os.path.dirname(os.path.abspath(__file__))
LIB = os.path.join(HERE, "lib")
REF = os.path.join(HERE, "..", "references")
sys.path.insert(0, LIB); sys.path.insert(0, HERE)
import check_walk, make_prompt, review  # noqa: E402
from core import load_rgba, premult_resize  # noqa: E402
import smear  # noqa: E402
from job import LABELS, report  # noqa: E402

CELL = (192, 208)
SAFE = (176, 196)       # the pet stays inside this box of the cell
COLS = 8
STAND_TO_SIT = 0.855    # standing height / sitting height used to size side actions. Middle of two approved cats
                        # (their hand-set sizes differ by about 11% either way); set "stand_to_sit" or "units" in
                        # pet.json after comparing a sitting and a standing frame in the preview.

# action -> how it is built. "grids": first existing choice wins. "play": how the app plays it.
REST_ORDER = ["idle8", "wait8", "wave8", "waveA8", "lick8", "lickA8", "pant8", "review8", "work8"]   # whose first pose becomes the rest picture

RECIPES = [
    dict(state="idle",    grids=[["idle8"]],             plan="idle8",   play="loop", view="sit", breathe=True, head=True),
    dict(state="waiting", grids=[["wait8"]],             plan="wait8",   play="loop", view="sit", breathe=True, head=True),
    dict(state="running", grids=[["work8"]],             plan="work8",   play="loop", view="sit", breathe=True, head_down=True),
    dict(state="review",  grids=[["review8"]],           plan="review8", play="once", view="sit", breathe=True, head=True),
    dict(state="waving",  grids=[["waveA8"], ["wave8"]], plan=None,      play="once", view="sit", breathe=True),
    dict(state="lick",    grids=[["lickA8"], ["lick8"]], plan=None,      play="once", view="sit", breathe=True, head=True),
    dict(state="pant",    grids=[["pant8"]],             plan="pant8",   play="once", view="sit", breathe=True, head=True),
    dict(state="turn",    grids=[["turn8"]],             plan="turn8",   play="once", view="side", len_frame=7),
    dict(state="stretch", grids=[["stretch8"]],          plan="stretch8", play="once", view="side", len_frame=0),
    dict(state="roll",    grids=[["roll8"]],             plan="roll8",   play="once", view="side", len_frame=0, lying=True),
    dict(state="failed",  grids=[["fail8"]],             plan="fail8",   play="hold", view="side", len_frame=0),
    dict(state="jumping", grids=[["jump8"]],             plan="jump8",   play="once", view="side", len_frame=7),
]


WANTED = ("waiting", "running", "review", "waving", "failed", "jumping")         # what the app shows a session's state with


def bbox(im, thr=16):
    a = np.asarray(im.getchannel("A")) > thr
    ys, xs = np.nonzero(a)
    return int(xs.min()), int(ys.min()), int(xs.max()) + 1, int(ys.max()) + 1


def run(cmd, log):
    r = subprocess.run([sys.executable, "-B", "-I", "-W", "ignore::DeprecationWarning"] + cmd, capture_output=True, text=True)
    log.append(dict(cmd=" ".join(os.path.basename(c) if os.sep in c else c for c in cmd), ok=r.returncode == 0,
                    tail=(r.stdout + r.stderr)[-400:]))
    if r.returncode:
        raise RuntimeError((r.stdout + r.stderr)[-1500:])
    return r.stdout


def no_interp_plan(plan):
    """Chibi style: play the drawn poses as they are (no in-between frames)."""
    p = json.loads(json.dumps(plan)); steps = []
    for s in p["steps"]:
        sway = s.pop("sway", None); steps.append(s)
        if sway:                                 # a small swing needs in-betweens: here the paw goes to the other drawn pose and back
            steps.append(dict(key=sway["key"], hold=int(sway["move"]) // 2, move=0))
    p["steps"] = steps
    for s in p["steps"]:
        s["hold"] = max(int(s.get("hold", 0)) + int(s.get("move", 0)), p.get("tick", 40))
        s["move"] = 0
    return p


def with_skips(plan, skips, most=320):
    """pet.json "skip": {"turn8": [3, 4]}: these drawings of the grid are not used (something in them is wrong). The program passes from the
    drawing before to the one after, a little slower than one step; the frames half way, where two views would mix, stay out."""
    gone = {int(v) - 1 for v in skips}; p = json.loads(json.dumps(plan)); steps = []
    if not gone:
        return p
    ends = {int(p["steps"][0]["key"]), int(p["steps"][-1]["key"])}
    if gone & ends:
        sys.exit("skip: the first and the last drawing of an action cannot be left out")
    for s in p["steps"]:
        if int(s["key"]) in gone:
            if steps:
                q = steps[-1]; q["move"] = min(most, int(q.get("move", 0)) + int(s.get("hold", 0)) + int(s.get("move", 0))); q["skip_middle"] = True
            continue
        steps.append(s)
    for i, s in enumerate(steps):                        # nothing left between two times the same drawing: it simply stays
        if i + 1 < len(steps) and steps[i + 1]["key"] == s["key"] and s.get("move"):
            s["hold"] = int(s.get("hold", 0)) + int(s["move"]); s["move"] = 0; s.pop("skip_middle", None)
    p["steps"] = steps
    return p


def idle_plan(plan, parts):
    """pet.json "idle_parts": ["blink", "ear"]: quiet sitting without the parts that were drawn badly; the drawn blink is always kept."""
    gone = ({4} if "ear" not in parts else set()) | ({5, 6, 7} if "tail" not in parts else set())
    p = json.loads(json.dumps(plan)); steps = [s for s in p["steps"] if int(s["key"]) not in gone]
    for s, t in zip(steps, steps[1:]):
        if s["key"] == t["key"]:
            s["move"] = 0
    p["steps"] = [s for s in steps if int(s.get("hold", 0)) or int(s.get("move", 0))]
    return p


def with_cuts(plan, cuts, tick=40):
    """pet.json "cuts": {"review8": ["3-4"]}: no in-between frames from frame 3 to frame 4 of that grid (nor back), because the
    ones the program made there show a doubled nose or a leg without a paw. The drawn poses are shown a little longer instead.
    "7~8": only the frames half way are left out.  "3-4@0.5": only the one at half of the way from 3 to 4 (not of the way back), as
    build-report.json names it: this is what the build writes itself for a frame a review found doubled."""
    cuts = [str(c) for c in cuts]; one = [c for c in cuts if "@" in c]
    pairs = {frozenset(int(v) - 1 for v in c.split("-")) for c in cuts if "-" in c and "@" not in c}
    thin = {frozenset(int(v) - 1 for v in c.split("~")) for c in cuts if "~" in c}
    p = json.loads(json.dumps(plan)); st, used = p["steps"], set()
    for i, s in enumerate(st):
        if i == len(st) - 1 and not p.get("loop", True):
            break
        way = (int(s["key"]), int(st[(i + 1) % len(st)]["key"])); pair = frozenset(way)
        if pair in thin and pair not in pairs:
            used.add(pair); s["skip_middle"] = True
        elif pair in pairs:
            used.add(pair); half = int(s.get("move", 0)) // 2 // tick * tick
            s["hold"] = max(int(s.get("hold", 0)) + int(s.get("move", 0)) - half, tick); s["move"] = 0
            st[(i + 1) % len(st)]["hold"] = int(st[(i + 1) % len(st)].get("hold", 0)) + half
        for c in one:                                    # a pair of drawings that is no longer played one after the other: nothing to leave out
            if tuple(int(v) - 1 for v in c.split("@")[0].split("-")) == way:
                s.setdefault("leave", []).append(float(c.split("@")[1]))
    for c in (pairs | thin) - used:
        sys.exit(f"cuts: frames {'-'.join(str(v + 1) for v in sorted(c))} do not follow each other in this action")
    return p


def low_width(im):
    """Median width of the lower part of a sitting pose (haunches and tail): does not change when the head moves."""
    a = np.asarray(im.getchannel("A")) > 64
    ys, xs = np.nonzero(a); y0, y1 = ys.min(), ys.max() + 1; h = y1 - y0
    return float(np.median([a[y].nonzero()[0].max() - a[y].nonzero()[0].min() for y in range(y1 - int(h * 0.30), y1 - int(h * 0.05))]))


def clean_edges(src, dst, lo=24):
    """Edge clean-up every generated image gets: faint haze removed, and the colour of see-through pixels taken
    from the nearest solid pixel, so no pale or grey rim appears whatever the picture is later drawn over."""
    from scipy import ndimage
    a = np.asarray(load_rgba(src)).copy()
    al = a[..., 3].astype(np.float32)
    al = np.clip((al - lo) * 255.0 / (250 - lo), 0, 255)
    solid = al >= 250
    if solid.any():
        idx = ndimage.distance_transform_edt(~solid, return_distances=False, return_indices=True)
        rgb = a[..., :3][idx[0], idx[1]]
        soft = ~solid
        a[..., :3][soft] = rgb[soft]
    a[..., 3] = al.astype(np.uint8)
    Image.fromarray(a, "RGBA").save(dst)


def bleed_sheet(im):
    """Give fully transparent pixels the colour of the nearest visible one (alpha stays 0): scaling the sheet in
    an app that does not premultiply then cannot pull a dark or white fringe into the edge."""
    from scipy import ndimage
    a = np.asarray(im).copy()
    vis = a[..., 3] > 0
    if vis.any() and not vis.all():
        idx = ndimage.distance_transform_edt(~vis, return_distances=False, return_indices=True)
        near = ndimage.binary_dilation(vis, iterations=4) & ~vis
        a[..., :3][near] = a[..., :3][idx[0], idx[1]][near]
    return Image.fromarray(a, "RGBA")


def foot_x(im, part=0.3):
    """x of the seated base: centre of the lowest part of the silhouette (the same definition for every sitting row)."""
    a = np.asarray(im.getchannel("A")) > 128
    ys, xs = np.nonzero(a)
    cut = ys.max() - (ys.max() - ys.min()) * part
    return float(xs[ys >= cut].mean())


def stand_still(k0, im, x, y, reach=40):
    """x at which `im` (the rest picture, scaled) covers the drawn pose k0 best: looked for around x, on the lower half
    only and with an outlying tail counting little. The middle of the silhouette alone will not do: a tail drawn a little
    longer moves it, and the whole animal would slide sideways on its planted paws at the start of the action."""
    h = im.height // 2
    top = y + im.height - h

    def flat(p):
        p = np.asarray(p).astype(np.float32); q = p[..., 3:4] / 255.0
        return np.concatenate([p[..., :3] * q + 110.0 * (1 - q), p[..., 3:4]], axis=2)
    A = flat(k0)[max(top, 0):y + im.height]; B = flat(im)[im.height - h + max(-top, 0):]
    n = min(len(A), len(B)); A, B = A[:n], B[:n]
    P = np.zeros((n, k0.width + 2 * (im.width + reach), 4), np.float32); P[..., :3] = 110.0
    off = im.width + reach; P[:, off:off + k0.width] = A
    cost = []
    for d in range(-reach, reach + 1):
        x0 = off + x + d
        cost.append(np.minimum(np.abs(P[:, x0:x0 + im.width] - B).mean(axis=2), 60.0).sum())
    return x + int(np.argmin(cost)) - reach


def head_down_scale(k0, base):
    """The size of the rest picture that fits a first pose with a lowered head.  Its height is no measure there; the lower half of the body
    is: outline and coat are laid over each other at each size from the plain ratio of heights to 15 % more."""
    kb, bb = bbox(k0), bbox(base); plain = (kb[3] - kb[1]) / (bb[3] - bb[1]); crop = base.crop(bb); pad = 80; low = (kb[3] - kb[1]) // 2
    flat = lambda p: p[..., :3] * (p[..., 3:4] / 255.0) + 110.0 * (1 - p[..., 3:4] / 255.0)

    def cost(s):
        im = premult_resize(crop, (max(1, round(crop.width * s)), max(1, round(crop.height * s)))); y = kb[3] - im.height
        at = ((k0, 0, 0), (im, stand_still(k0, im, int(round(foot_x(k0) - foot_x(im))), y), y)); two = []
        for q, x0, y0 in at:
            c = Image.new("RGBA", (k0.width + 2 * pad, k0.height + 2 * pad), (0, 0, 0, 0)); c.paste(q, (x0 + pad, y0 + pad))
            two.append(np.asarray(c).astype(np.float32)[kb[3] + pad - low:kb[3] + pad])
        a, b = (t[..., 3] > 128 for t in two); either = a | b
        return 1 - (a & b).sum() / either.sum() + np.minimum(np.abs(flat(two[0]) - flat(two[1])).mean(axis=2), 60.0)[either].mean() / 300.0
    return min((plain * (1 + 0.01 * i) for i in range(16)), key=cost)


def rest_into_keys(kd, base, s=None):
    """The rest picture (the approved base) fitted to the size and place of the action's drawn first pose (s: at this size). The
    action keeps its own drawing; add_rest() then leads from the rest picture into it and back out, so every
    sitting action starts from, and returns to, exactly the idle picture. (Painting the rest picture's pixels
    into the drawn poses was tried first: where the two drawings differ it leaves a doubled outline.)"""
    k0 = load_rgba(os.path.join(kd, "00.png"))
    kb, bb = bbox(k0), bbox(base)
    s = s or (kb[3] - kb[1]) / (bb[3] - bb[1])
    crop = base.crop(bb)
    fit_ = premult_resize(crop, (max(1, round(crop.width * s)), max(1, round(crop.height * s))))
    y = kb[3] - fit_.height
    x = stand_still(k0, fit_, int(round(foot_x(k0) - foot_x(fit_))), y)
    # the drawn poses are cut close: where the rest picture is taller or wider than they are (a head that is down), the canvas of all of
    # them grows.  Pasting it where there was room cut its feet off and set it lower
    up, left, right = max(0, -y), max(0, -x), max(0, x + fit_.width - k0.width)
    mp = os.path.join(kd, "meta.json"); meta = json.load(open(mp))
    if up or left or right:
        for f in sorted(os.listdir(kd)):
            if f.endswith(".png"):
                im = load_rgba(os.path.join(kd, f)); big = Image.new("RGBA", (im.width + left + right, im.height + up), (0, 0, 0, 0))
                big.alpha_composite(im, (left, up)); big.save(os.path.join(kd, f))
        wp = os.path.join(kd, "static_w.pgm")            # where the body never moves, in the same pixels
        if os.path.exists(wp):
            w = Image.open(wp); bigw = Image.new(w.mode, (w.width + left + right, w.height + up), 0); bigw.paste(w, (left, up)); bigw.save(wp)
        k0 = load_rgba(os.path.join(kd, "00.png")); x, y = x + left, y + up
        meta.update(canvas=list(k0.size))
    new0 = Image.new("RGBA", k0.size, (0, 0, 0, 0)); new0.alpha_composite(fit_, (x, y))
    meta.update(anchor_x=foot_x(new0), ground_y=bbox(new0)[3], rest="base")
    json.dump(meta, open(mp, "w"), indent=1)
    return new0


def add_rest(d, rest, interpolate, n_mid=3, tick=40, back=True):
    """Put the rest picture in front of (and with back=True behind) a smoothed action, with a short morph to and from it."""
    import interp
    mp = os.path.join(d, "meta.json"); meta = json.load(open(mp))
    names = sorted(f for f in os.listdir(d) if f.endswith(".png"))
    frames = [load_rgba(os.path.join(d, f)) for f in names]
    first = frames[0]
    ts = [round(t * t * (3 - 2 * t), 3) if n_mid > 4 else t for t in ((i + 1) / (n_mid + 1) for i in range(n_mid))]
    mids = interp.between(rest, first, ts) if interpolate else []
    mids = smear.drop(mids, tick, rest, first)[0]
    seq = [rest] + mids + frames + [first] + mids[::-1] + [rest]
    durs = [tick] * (1 + len(mids)) + list(meta["durations"]) + [tick] * (2 + len(mids))
    if not back:
        seq, durs = [rest] + mids + frames, [tick] * (1 + len(mids)) + list(meta["durations"])
    for f in names:
        os.remove(os.path.join(d, f))
    for i, f in enumerate(seq):
        f.save(os.path.join(d, f"{i:03d}.png"))
    meta.update(n=len(seq), durations=durs, rest_frames=1 + len(mids))
    json.dump(meta, open(mp, "w"), indent=1)


def blink_patches(rest, blink_path, eyes):
    """Half-closed and closed eyes drawn by the image model (two poses side by side), with only the eye patches
    pasted onto the rest picture, so nothing else can differ from it. eyes: [[cx, cy, rx, ry], ...] in rest.png pixels."""
    from scipy import ndimage
    g = load_rgba(blink_path)
    al = np.asarray(g.getchannel("A")) > 64
    cols = np.nonzero(al.any(0))[0]
    gaps = np.nonzero(np.diff(cols) > 8)[0]
    cut = cols[gaps[np.argmax(np.diff(cols)[gaps])]] + 4 if len(gaps) else g.width // 2
    yy, xx = np.mgrid[0:rest.height, 0:rest.width]
    m = np.zeros((rest.height, rest.width), np.float32)
    for cx, cy, rx, ry in eyes:
        m = np.maximum(m, (((xx - cx) / (rx * 1.35)) ** 2 + ((yy - cy) / (ry * 1.35)) ** 2 < 1).astype(np.float32))
    m = ndimage.gaussian_filter(m, max(2.0, 0.12 * min(e[3] for e in eyes)))
    rb = bbox(rest); out = []
    for part in (g.crop((0, 0, cut, g.height)), g.crop((cut, 0, g.width, g.height))):
        pb = bbox(part); crop = part.crop(pb)
        s = (rb[3] - rb[1]) / crop.height
        fit_ = premult_resize(crop, (max(1, round(crop.width * s)), rb[3] - rb[1]))
        lay = Image.new("RGBA", rest.size, (0, 0, 0, 0))
        # same head: line up the top of the two silhouettes and their mean x over the upper third
        def head_x(im_, box):
            a_ = np.asarray(im_.getchannel("A")) > 128
            top = a_[box[1]: box[1] + (box[3] - box[1]) // 3]
            return float(np.nonzero(top)[1].mean())
        lay.alpha_composite(fit_, (0, rb[1]))
        dx = int(round(head_x(rest, rb) - head_x(lay, (0, rb[1], 0, rb[3]))))
        lay = Image.new("RGBA", rest.size, (0, 0, 0, 0)); lay.alpha_composite(fit_, (max(0, dx), rb[1])) if dx >= 0 else lay.alpha_composite(fit_.crop((-dx, 0, fit_.width, fit_.height)), (0, rb[1]))
        A, B = np.asarray(rest).astype(np.float32), np.asarray(lay).astype(np.float32)
        res = A.copy()
        for cx, cy, rx, ry in eyes:
            # the redrawn head is never in quite the same place: slide the drawing until the fur AROUND this eye
            # matches the rest picture best, then paste only the eye
            r = ((xx - cx) / rx) ** 2 + ((yy - cy) / ry) ** 2
            ring = (r > 1.5 ** 2) & (r < 2.3 ** 2) & (A[..., 3] > 200)
            best, bd = None, (0, 0)
            R = int(max(6, rx))
            for dy in range(-R, R + 1, 1):
                for dx_ in range(-R, R + 1, 1):
                    Bs = np.roll(np.roll(B, dy, 0), dx_, 1)
                    e = float(np.abs(Bs[ring][:, :3] - A[ring][:, :3]).mean()) + 60.0 * float((Bs[ring][:, 3] < 200).mean())
                    if best is None or e < best:
                        best, bd = e, (dy, dx_)
            Bs = np.roll(np.roll(B, bd[0], 0), bd[1], 1)
            me = ndimage.gaussian_filter((r < 1.35 ** 2).astype(np.float32), max(1.5, 0.12 * ry))
            mm = (me * (Bs[..., 3] > 200))[..., None]
            res = res * (1 - mm) + Bs * mm
        res[..., 3] = A[..., 3]
        out.append(Image.fromarray(res.astype(np.uint8), "RGBA"))
    return out


def blink_frames(base, eyes):
    """Half-closed and closed eyes painted on the rest picture. eyes: [[cx, cy, rx, ry], ...] in base pixels.
    Meant for flat, drawn styles; a realistic pet should get an `idle8` grid instead."""
    from PIL import ImageDraw
    a = np.asarray(base).astype(np.float32)
    out = []
    for close in (0.55, 1.0):
        im = base.copy(); d = ImageDraw.Draw(im)
        for cx, cy, rx, ry in eyes:
            yy, xx = np.mgrid[0:base.height, 0:base.width]
            r = ((xx - cx) / rx) ** 2 + ((yy - cy) / ry) ** 2
            ring = (r > 1.25 ** 2) & (r < 1.5 ** 2) & (a[..., 3] > 250)
            fur = tuple(int(v) for v in np.median(a[ring][:, :3], axis=0))
            inner = a[(r < 1) & (a[..., 3] > 250)][:, :3]
            dark = tuple(int(v) for v in inner[inner.sum(1).argsort()[: max(1, len(inner) // 20)]].mean(0))
            if close < 1:   # upper lid comes down over the top part of the eye
                lid_y = cy - ry * 1.12 + 2 * ry * 1.12 * close
                mask = Image.new("L", base.size, 0); md = ImageDraw.Draw(mask)
                md.ellipse([cx - rx * 1.12, cy - ry * 1.12, cx + rx * 1.12, cy + ry * 1.12], fill=255)
                md.rectangle([0, lid_y, base.width, base.height], fill=0)
                im.paste(Image.new("RGBA", base.size, fur + (255,)), (0, 0), mask)
                d.arc([cx - rx * 1.05, lid_y - ry * 0.5, cx + rx * 1.05, lid_y + ry * 0.5], 0, 180, fill=dark + (255,), width=max(3, int(ry * 0.14)))
            else:
                d.ellipse([cx - rx * 1.12, cy - ry * 1.12, cx + rx * 1.12, cy + ry * 1.12], fill=fur + (255,))
                d.arc([cx - rx, cy - ry * 0.35, cx + rx, cy + ry * 0.75], 0, 180, fill=dark + (255,), width=max(3, int(ry * 0.14)))
        out.append(im)
    return out


# standing height / sitting height by species when pet.json does not give "stand_to_sit".  The dog value is an
# estimate (a sitting dog is nearly as tall as it stands) and has not been compared with a hand-sized pet.
STAND_TO_SIT_BY = {"cat": STAND_TO_SIT, "dog": 0.95}


def stand_to_sit(pet):
    return float(pet.get("stand_to_sit", STAND_TO_SIT_BY.get(pet.get("species", "cat"), STAND_TO_SIT)))


def solid(im):
    return int((np.asarray(im.getchannel("A")) > 128).sum())


def stand_ref(turn, side_base, pet):
    """What this pet looks like standing: (sitting height, area, length), all in the pixels of one drawing.
    The turn grid shows the same animal sitting (first pose) and standing (last pose) at one scale, so it gives the true
    relation for this pet; without it the side base and a number per species have to do."""
    if turn:
        b = bbox(turn["stand"]); return turn["unit"], solid(turn["stand"]), b[2] - b[0]
    b = bbox(side_base); return (b[3] - b[1]) / stand_to_sit(pet), solid(side_base), b[2] - b[0]


def side_unit(frames, rec, ref):
    """Sitting height of the pet in this row's pixels.  By the area of the frame in which it stands: area changes
    little when the head hangs or the tail moves, where height or length alone was off by up to a third, and when a
    drawing has a longer body than another it splits the difference.  A row in which it only lies: by its length."""
    unit, area, length = ref
    if rec.get("lying"):                     # 0.96: the middle of two approved cats (1.02 and 0.90)
        return 0.96 * float(np.median([b[2] - b[0] for b in map(bbox, frames)])) / length * unit
    return unit * (solid(frames[rec["len_frame"]]) / area) ** 0.5


def side_by_side(parts, tick, interpolate, back):
    """Play several pieces one after the other as one row.  parts: [dict(frames, durations, unit, ground, x)] where unit
    is the sitting height in the piece's own pixels and x its sitting place, or None: then its first frame is laid
    on the last frame of the piece before (best overlap of the two silhouettes).  Everything is brought to the scale
    of the piece with the largest drawing; between two pieces up to three in-between frames, smeared ones left out."""
    import interp
    U = max(p["unit"] for p in parts); done = []
    for p in parts:
        s = U / p["unit"]
        fr = [premult_resize(f, (round(f.width * s), round(f.height * s))) if abs(s - 1) > 0.002 else f for f in p["frames"]]
        g = p["ground"] * s
        if p.get("x") is not None:
            off = -p["x"] * s
        else:
            pf, poff, pg = done[-1]["fr"][-1], done[-1]["off"], done[-1]["g"]
            q = 4
            def mask(im, gy):                # rows counted from the ground line, columns from the image's left edge
                a = np.asarray(im.getchannel("A")) > 128; h = int(U * 1.6); top = int(round(gy)) - h
                a = a[max(0, top): int(round(gy))]; a = np.pad(a, ((h - a.shape[0], 0), (0, 0))); return a[::q, ::q]
            A, B = mask(pf, pg), mask(fr[0], g); wa, wb = A.shape[1], B.shape[1]
            best = (-1, 0)
            for d in range(-wb + 1, wa):
                i0, i1 = max(0, d), min(wa, d + wb)
                inter = int((A[:, i0:i1] & B[:, i0 - d:i1 - d]).sum()); best = max(best, (inter, d))
            off = poff + best[1] * q
        done.append(dict(fr=fr, off=off, g=g, du=list(p["durations"]), move=p.get("move")))
    # The last piece must end where the first began, or the pet jumps sideways when it is back in quiet sitting.  What
    # the drawings drifted is given back during the action: in the air when it says which frames those are.
    shift = [[0.0] * len(d["fr"]) for d in done]
    if back:
        drift = done[-1]["off"] - done[0]["off"]
        i = next((i for i, d in enumerate(done) if d["move"]), len(done) // 2); i0, i1 = done[i]["move"] or (0, len(done[i]["fr"]) - 1)
        for k in range(len(done)):
            for f in range(len(shift[k])):
                t = 0.0 if k < i else 1.0 if k > i else min(1.0, max(0.0, (f - i0) / max(1, i1 - i0)))
                shift[k][f] = -drift * t
    left = min(d["off"] + min(sh) for d, sh in zip(done, shift))
    W = int(max(d["off"] + max(sh) + max(f.width for f in d["fr"]) for d, sh in zip(done, shift)) - left) + 2
    up = max(d["g"] for d in done); H = int(up + max(max(f.height for f in d["fr"]) - d["g"] for d in done)) + 2
    out, dur, seams = [], [], []
    for d, sh in zip(done, shift):
        fr = []
        for f, dx in zip(d["fr"], sh):
            c = Image.new("RGBA", (W, H), (0, 0, 0, 0)); c.paste(f, (int(round(d["off"] + dx - left)), int(round(up - d["g"])))); fr.append(c)
        if out:
            seams.append(len(out))
            if interpolate:
                ts = [0.25, 0.5, 0.75]; kept, kd, before = smear.drop(interp.between(out[-1], fr[0], ts), tick, out[-1], fr[0], ts, lambda t, a=out[-1], b=fr[0]: interp.between(a, b, t))
                dur[-1] += before; out += kept; dur += kd
        out += fr; dur += d["du"]
    return out, dur, -left, up, U, seams


def drawn_from(kof, pick, n, at=None):
    """For each frame the drawing it is, "waveA8 3", or the two it was made between and how far along the way, "waveA8 3-4@0.5"."""
    name = lambda k: (pick[k // 8] if len(pick) > 1 else pick[0], k % 8 + 1 if len(pick) > 1 else k + 1)
    out, last = [], None; ks = [k for k in kof if k is not None]
    for i, k in enumerate(kof):
        if k is not None:
            last = k; out.append("%s %d" % name(k)); continue
        nxt = next((q for q in kof[i:] if q is not None), ks[0] if ks else 0); (g, a), (h, b) = name(last if last is not None else nxt), name(nxt)
        out.append((f"{g} {a}-{b}" if g == h else f"{g} {a}-{h} {b}") + (f"@{at[i]:g}" if at and i < len(at) and at[i] is not None and g == h and a != b else ""))
    return (out + ["?"] * n)[:n]


def runs_of(where):
    """[["waveA8 3-4", first frame, last frame], ...], as it stands in build-report.json."""
    out = []
    for i, w in enumerate(where):
        if out and out[-1][0] == w:
            out[-1][2] = i
        else:
            out.append([w, i, i])
    return out


def fit(frames, meta, k):
    """One scale for the whole row, as large as the safe box allows, ground on a fixed line."""
    boxes = [bbox(f) for f in frames]
    x0, y0 = min(b[0] for b in boxes) - 2, min(b[1] for b in boxes) - 2
    x1, y1 = max(b[2] for b in boxes) + 2, max(b[3] for b in boxes) + 2
    w, h = x1 - x0, y1 - y0
    s = min(SAFE[0] * k / w, SAFE[1] * k / h)
    tw, th = max(1, round(w * s)), max(1, round(h * s))
    ox = (CELL[0] * k - tw) // 2
    oy = CELL[1] * k - (CELL[1] - SAFE[1]) // 2 * k - th
    cells = []
    for f in frames:
        view = Image.new("RGBA", (w, h), (0, 0, 0, 0)); view.paste(f, (-x0, -y0))
        cell = Image.new("RGBA", (CELL[0] * k, CELL[1] * k), (0, 0, 0, 0))
        cell.alpha_composite(premult_resize(view, (tw, th)), (ox, oy))
        cells.append(cell)
    cells, n = smear.fill_pinholes(cells, k)
    if n and k == 2:
        print(f"          {n} pinholes in the coat closed", flush=True)
    return cells, s / k, ((ox + (meta["anchor_x"] - x0) * s) / k, (oy + (meta["ground_y"] - y0) * s) / k)


def sheet(cells, k, path):
    rows = -(-len(cells) // COLS)
    im = Image.new("RGBA", (COLS * CELL[0] * k, rows * CELL[1] * k), (0, 0, 0, 0))
    for i, c in enumerate(cells):
        im.paste(c, ((i % COLS) * CELL[0] * k, (i // COLS) * CELL[1] * k))
    bleed_sheet(im).save(path)


def tell(done, total, label=""):
    report("build", done, total, f"正在把图拼成动画：{label}" if label else "图都拼成动画了")


def still_to_try(work, out, pet, st, no_images=False):
    """What may still mend an action somebody wants to leave out; "" when nothing is left."""
    grids = [g for r in RECIPES if r["state"] == st for pick in r["grids"] for g in pick if os.path.exists(os.path.join(work, "grids", g + ".png"))]
    if not grids:
        return ""
    g = grids[0]; pack = os.path.join(out, pet["id"]); q = os.path.join(pack, "quality.json"); r = (json.load(open(q)).get("review") or {}) if os.path.exists(q) else {}
    names = ("turn-to-side", "turn-to-sit") if st == "turn" else (st,); plain = [x for x in r.get("faults", []) if x.get("mark") == "plain"] if r.get("pack") == review.digest(pack) else []
    first = {(x["what"], x.get("always")): x for x in plain if x["frames"] != ["the same place"]}          # a fault of the turn is written once and named in the actions that hold the turn
    mine = [first.get((x["what"], x.get("always")), x) for x in plain if x["action"] in names]
    if mine and all(review.left_out(pack, x) for x in mine):
        return ("What the review found in it lies in frames the program made between two drawings, and from the next build on the program leaves these out by itself. "
                "That costs no image: build without --leave-out and have it looked at again")
    lp = os.path.join(work, "archive", "log.json"); log = json.load(open(lp, encoding="utf-8")) if os.path.exists(lp) else []
    since = max((k + 1 for k, e in enumerate(log) if e["asked"] and e["image"].startswith("base-")), default=0)
    again = sum(bool(e["asked"]) and e["image"] == g for e in log[since:]); done = again >= 2 or any(e.get("limit") == g for e in log[since:])
    if os.path.exists("request.json") and os.path.exists("status.json"):
        im = json.load(open("status.json", encoding="utf-8")).get("images") or {}
        done = done or im.get("max", 99) - im.get("used", 0) <= 3           # three are kept for the key actions
    return "" if done or no_images else f"{g} was drawn again {again} time{'' if again == 1 else 's'}, two are allowed and there are images: redraw.py {work} {g} --why \"...\", build and look again. The image service gives no more images at all: add --no-images"


def cuts_of_review(work, pack, pet):
    """What the review of the pack that is there found plainly wrong in frames the program made between two drawings (a face or a paw twice,
    a part that fades): these frames, and only these, are left out from now on.  The program writes them into pet.json "cuts" itself; whoever
    runs the build has nothing to edit.  Not for a fault of the movement (a jump, a stop): fewer frames do not mend that.  Returns what is new: {grid: ["2-3@0.5"]}."""
    q = os.path.join(pack, "quality.json"); r = (json.load(open(q)).get("review") or {}) if os.path.exists(q) else {}; new = {}
    for x in r.get("faults", []) if r.get("pack") == review.digest(pack) else ():
        for g, cut in review.left_out(pack, x) if x.get("mark") == "plain" else ():
            if cut not in [str(c) for c in pet.get("cuts", {}).get(g, [])] + new.get(g, []):
                new.setdefault(g, []).append(cut)
    if new:
        p = os.path.join(work, "pet.json"); own = json.load(open(p, encoding="utf-8"))
        for g, cuts in new.items():
            half = {"~".join(v) for c in cuts if "@" not in c for v in (c.split("-"), c.split("-")[::-1])}        # "2~3" asked for less than is needed now
            for d in (own, pet):
                d.setdefault("cuts", {})[g] = [c for c in d.get("cuts", {}).get(g, []) if str(c) not in half] + cuts
        json.dump(own, open(p, "w", encoding="utf-8"), ensure_ascii=False, indent=1)
        print("the review found faults in frames the program made between two drawings; they are left out from now on (written into pet.json \"cuts\"): "
              + "; ".join(f"{g} {', '.join(v)}" for g, v in sorted(new.items())), flush=True)
    return new


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("work"); ap.add_argument("out"); ap.add_argument("--only", default=""); ap.add_argument("--keep-proc", action="store_true"); ap.add_argument("--rest-only", action="store_true", help="only write work/rest.png (the idle picture), e.g. before drawing the blink")
    ap.add_argument("--leave-out", nargs="+", default=[], metavar="ACTION=WHY", help="actions that still have a fault after the allowed redraws, e.g. roll=\"a pose is missing between frame 46 and 47\"; pet.json tells the owner")
    ap.add_argument("--no-images", action="store_true", help="with --leave-out: the image service gives no more images, nothing can be drawn again")
    ap.add_argument("--no-walk", action="store_true", help="leave the walk out of the pack (when walk_step.py ended with \"passed\": false); pet.json then says so and why")
    a = ap.parse_args()
    pet = json.load(open(os.path.join(a.work, "pet.json")))
    if os.path.exists("request.json"):            # job folder mode: the app decides id and name
        rq = json.load(open("request.json", encoding="utf-8"))["pet"]
        pet["id"], pet["name"] = rq["id"], rq["name"]
    pid = pet.get("id") or pet["name"].lower()
    out = os.path.join(a.out, pid); os.makedirs(out, exist_ok=True)
    tmp = os.path.join(a.work, "proc") if a.keep_proc else tempfile.mkdtemp(prefix="petbuild-")
    os.makedirs(os.path.join(tmp, "clean"), exist_ok=True)

    def cleaned(path):
        if not os.path.exists(path):
            return path
        dst = os.path.join(tmp, "clean", os.path.basename(path))
        if not os.path.exists(dst) or os.path.getmtime(dst) < os.path.getmtime(path):
            clean_edges(path, dst)
        return dst
    base = cleaned(os.path.join(a.work, "base-front.png"))
    side_path = cleaned(os.path.join(a.work, "base-side.png"))
    base_im = load_rgba(base) if os.path.exists(base) else None
    # The rest picture (idle) comes from the same batch of drawings as the actions: the first pose of the idle grid,
    # or of the first sitting grid there is. The base image is only used when pet.json says "rest": "base".
    # (An idle taken from the base and joined to the actions by a morph visibly changes the head shape.)
    rest_im, rest_src = base_im, "base-front"
    if pet.get("rest", "auto") != "base":
        src = next((n for n in REST_ORDER if os.path.exists(os.path.join(a.work, "grids", n + ".png"))), None)
        if src:
            log0 = []
            opts0 = ["per_frame=1.0", "alpha_lo=24", "name=_rest"] + (["static=1", "sthr=8"] if pet.get("dark_coat") else [])
            run([os.path.join(LIB, "rows.py"), src, cleaned(os.path.join(a.work, "grids", src + ".png")), os.path.join(tmp, "keys"), base] + opts0, log0)
            k0 = load_rgba(os.path.join(tmp, "keys", "_rest", "00.png"))
            rest_im, rest_src = k0.crop(bbox(k0)), src + " frame 1"
    if rest_im is not None:
        rest_im.save(os.path.join(a.work, "rest.png"))
    if a.rest_only:
        print("rest picture:", rest_src, "->", os.path.join(a.work, "rest.png")); return
    side_base = load_rgba(side_path) if os.path.exists(side_path) else None
    chibi = pet.get("style", "realistic") == "chibi"
    interpolate = bool(pet.get("interpolate", not chibi))
    only = set(filter(None, a.only.split(",")))
    known = [r["state"] for r in RECIPES] + ["walk"]
    left = dict((x.split("=", 1) + [""])[:2] for x in a.leave_out)
    if set(left) - set(known) or {"idle", "waiting"} & set(left) or not all(left.values()):
        sys.exit("--leave-out wants ACTION=WHY, for one of: " + ", ".join(k for k in known if k not in ("idle", "waiting")) + ". A pet has to sit and to wait")
    if "turn" in left:                                      # without the turn there is no way from sitting to the side view
        left.update({k: "it needs the turn, and that has a fault: " + left["turn"] for k in ("walk", "stretch", "roll", "failed", "jumping") if k not in left})
    for st in [k for k in left if k != "walk"]:             # an action is left out when nothing is left to try, not at the first fault
        why = still_to_try(a.work, a.out, pet, st, a.no_images)
        if why:
            sys.exit(f"--leave-out {st}: not yet. " + why)
    cuts_of_review(a.work, out, pet)
    a.no_walk = a.no_walk or "walk" in left
    for sp in (os.path.join(a.work, w, "state.json") for w in ("walk", "walk-left", "walk-right")) if a.no_walk and not only else ():
        if os.path.exists(sp) and json.load(open(sp)).get("ended") is False:
            sys.exit("the walk was begun and is not finished: walk_step.py still wants something (marks to look at, a grid, one more run). Run it again and do what it says until it answers \"done\"; "
                     "it says itself when a walk has to be left out. No image can be made any more: walk_step.py <work> --no-more")
    if only - set(known):
        sys.exit("unknown in --only: " + ", ".join(sorted(only - set(known))) + "; have: " + ", ".join(known))
    todo = [r["state"] for r in RECIPES if r["state"] not in left and (not only or r["state"] in only or (r["state"] == "turn" and only & {"stretch", "roll", "failed", "jumping"})) and any(
        all(os.path.exists(os.path.join(a.work, "grids", n + ".png")) for n in g) for g in r["grids"])]
    walks = [] if a.no_walk or only and "walk" not in only else [w for w in ("walk", "walk-left", "walk-right") if os.path.exists(os.path.join(a.work, w, "out", "meta.json"))]
    whole = not only                                        # a look at a few actions in between is not a step of its own for the owner
    t_start = time.time()
    report, built, sit_ref = dict(actions={}, skipped={}), [], []
    turn = None                   # the getting-up piece, once built: every side action starts and ends with it
    tick = 40

    def pose_frames(d):
        return [load_rgba(os.path.join(d, f)) for f in sorted(os.listdir(d)) if f.endswith(".png")]
    for rec in RECIPES:
        st = rec["state"]
        if st in left:
            report["skipped"][st] = "left out: " + left[st]; continue
        needed = st == "turn" and only & {"stretch", "roll", "failed", "jumping"}
        if only and st not in only and not needed:
            continue
        pick = next((g for g in rec["grids"] if all(os.path.exists(os.path.join(a.work, "grids", n + ".png")) for n in g)), None)
        if pick is None:
            report["skipped"][st] = "no grid"; continue
        if rec["view"] == "side" and side_base is None:
            report["skipped"][st] = "no base-side.png"; continue
        row = pick[0]
        log = []
        if whole:
            tell(todo.index(st), len(todo) + len(walks), LABELS[st])
        print(f"[{todo.index(st) + 1}/{len(todo)}, {(time.time() - t_start) / 60:.0f} min] {st} ...", flush=True)
        try:
            opts = ["per_frame=1.0", "alpha_lo=24", f"name={st}"]
            if pet.get("dark_coat") and rec["view"] == "sit":
                opts += ["static=1", "sthr=8"] + (["free=0,0,1,0.5"] if rec.get("head") else [])
            if st == "turn" and make_prompt.tail_side(pet) == "back":
                opts.append("even_paws=" + pet.get("side_facing", "left"))
            ref = base if rec["view"] == "sit" else side_path
            run([os.path.join(LIB, "rows.py"), row, "+".join(cleaned(os.path.join(a.work, "grids", n + ".png")) for n in pick),
                 os.path.join(tmp, "keys"), ref] + opts, log)
            plan = json.load(open(os.path.join(REF, "plans", (rec["plan"] or row) + ".json")))
            lie = None
            if st == "roll":
                lp = os.path.join(a.work, "grids", "lie8.png")
                if not os.path.exists(lp):
                    report["skipped"][st] = "no grid lie8 (lying down before the roll): without it the pet would jump from sitting to lying"
                    print(f"{st:9s} left out: needs grids/lie8.png", flush=True); continue
                run([os.path.join(LIB, "rows.py"), "lie8", cleaned(lp), os.path.join(tmp, "keys"), ref, "per_frame=1.0", "alpha_lo=24", "name=_lie"], log)
                lplan = json.load(open(os.path.join(REF, "plans", "lie8.json")))
                lpp = os.path.join(tmp, "lie-plan.json"); lplan = with_cuts(lplan, pet.get("cuts", {}).get("lie8", [])); json.dump(lplan if interpolate else no_interp_plan(lplan), open(lpp, "w"))
                run([os.path.join(LIB, "smooth.py"), os.path.join(tmp, "keys", "_lie"), os.path.join(tmp, "smooth", "_lie"), lpp], log)
                lm = json.load(open(os.path.join(tmp, "smooth", "_lie", "meta.json"))); lk = pose_frames(os.path.join(tmp, "keys", "_lie"))[:int(lplan["steps"][-1]["key"]) + 1]      # the roll begins with the pose before the last
                lu = side_unit(lk, dict(len_frame=0), stand_ref(turn, side_base, pet))
                lie = dict(unit=lu, last=lk[-1], piece=dict(frames=pose_frames(os.path.join(tmp, "smooth", "_lie")), durations=list(lm["durations"]), unit=lu, ground=lm["ground_y"], where=drawn_from(lm["key_of_frame"], ["lie8"], lm["n"], lm.get("t_of_frame"))))
            rest = None
            if (rec["view"] == "sit" or st == "turn") and rest_im is not None:
                at = None; rb = bbox(rest_im)        # the size at which the rest picture ends up as big on the screen as in quiet sitting
                if st != "turn" and row in pet.get("units", {}):
                    at = float(pet["units"][row]) / (rb[3] - rb[1])
                elif rec.get("head_down"):
                    at = head_down_scale(load_rgba(os.path.join(tmp, "keys", st, "00.png")), rest_im)
                rest = rest_into_keys(os.path.join(tmp, "keys", st), rest_im, at)
            if st == "idle" and "idle_parts" in pet:
                plan = idle_plan(plan, pet["idle_parts"])
            plan = with_skips(plan, pet.get("skip", {}).get(pick[0], []))
            if not interpolate:
                plan = no_interp_plan(plan)
            plan = with_cuts(plan, pet.get("cuts", {}).get(pick[0], []))
            pp = os.path.join(tmp, f"{st}-plan.json"); json.dump(plan, open(pp, "w"))
            d = os.path.join(tmp, "smooth", st)
            run([os.path.join(LIB, "smooth.py"), os.path.join(tmp, "keys", st), d, pp], log)
            sm = json.load(open(os.path.join(d, "meta.json"))); where = drawn_from(sm["key_of_frame"], pick, sm["n"], sm.get("t_of_frame"))
            if rest is not None and st != "idle":
                add_rest(d, rest, interpolate, n_mid=7 if rec.get("head_down") else 3, back=st != "turn")     # a head that goes down needs more time
                k = json.load(open(os.path.join(d, "meta.json"))); r = k["rest_frames"]; way = ["the way from quiet sitting"] * r
                where = way + where + (["%s 1" % pick[0]] + way if st != "turn" else [])
            if rec.get("breathe") and interpolate and not chibi:
                d2 = os.path.join(tmp, "breathe", st)
                run([os.path.join(LIB, "breathe.py"), d, d2], log); d = d2
                where = [where[i] for i in json.load(open(os.path.join(d, "meta.json")))["frame_was"]]
            meta = json.load(open(os.path.join(d, "meta.json")))
            frames = [load_rgba(os.path.join(d, f)) for f in sorted(os.listdir(d)) if f.endswith(".png")]
            keys0 = load_rgba(os.path.join(tmp, "keys", st, "00.png"))
            if row in pet.get("units", {}):
                unit, how = float(pet["units"][row]), "given"
            elif rec["view"] == "sit":
                b = bbox(keys0); unit, how = float(b[3] - b[1]), "first frame height"
                if rec.get("head_down") and rest is not None:      # the rest picture was fitted to the lower half of the body: its height is the sitting height
                    b = bbox(rest); unit, how = float(b[3] - b[1]), "rest picture laid over the lower half of the body"
                sit_ref.append((st, unit, low_width(keys0), bool(rec.get("head_down")) and rest is None))
            else:
                kd = os.path.join(tmp, "keys", st)
                kf = pose_frames(kd); how = "area against the standing pose"
                if st == "turn":
                    b = bbox(kf[0]); unit, how = float(b[3] - b[1]), "its own sitting pose"
                elif st == "roll" and lie:
                    # the same lying pose ends one drawing and starts the other: equal length
                    lb, rb = bbox(lie["last"]), bbox(kf[0]); unit = lie["unit"] * (rb[2] - rb[0]) / (lb[2] - lb[0]); how = "length against lie8"
                else:
                    unit = side_unit(kf, rec, stand_ref(turn, side_base, pet)); how = "body length" if rec.get("lying") else how
            shared = []
            if st == "turn":
                turn = dict(frames=frames, durations=list(meta["durations"]), unit=unit, ground=meta["ground_y"], x=meta["anchor_x"], stand=kf[-1], where=where)
            elif rec["view"] == "side" and turn:
                # sit -> stand -> the action -> stand -> sit, as one row: the app cuts to and from quiet sitting
                kof = meta.get("key_of_frame") or []
                air = (kof.index(1), kof.index(5)) if st == "jumping" and 1 in kof and 5 in kof else None
                parts = [dict(turn, same=1)] + ([lie["piece"]] if lie else []) + [dict(frames=frames, durations=list(meta["durations"]), unit=unit, ground=meta["ground_y"], move=air, where=where)]
                if rec["play"] != "hold":
                    parts += ([dict(lie["piece"], frames=lie["piece"]["frames"][::-1], durations=lie["piece"]["durations"][::-1], where=lie["piece"]["where"][::-1])] if lie else [])
                    parts += [dict(turn, frames=turn["frames"][::-1], durations=turn["durations"][::-1], x=None, where=turn["where"][::-1], same=-1)]
                frames, du, ax, gy, unit, seams = side_by_side(parts, tick, interpolate, rec["play"] != "hold")
                meta = dict(meta, durations=du, anchor_x=ax, ground_y=gy); where = ["between two pieces"] * len(frames)
                for p, end in zip(parts, seams + [len(frames)]):
                    where[end - len(p["where"]):end] = p["where"]
                    if p.get("same"):                    # these frames are the pictures of turn-to-side, forwards (1) or backwards (-1): a reviewer looks at them once
                        shared.append([end - len(p["where"]), end - 1, p["same"]])
            entry = dict(state=st, frames=len(frames), durations=meta["durations"], play=rec["play"], columns=COLS, cell=list(CELL))
            for k in (1, 2):
                cells, s, anchor = fit(frames, meta, k)
                name = f"{st}{'' if k == 1 else '@2x'}.png"
                sheet(cells, k, os.path.join(out, name))
                entry["sheet" if k == 1 else "sheet2x"] = name
                if k == 1:
                    cells1 = cells
                    entry.update(row=0, anchor=[round(anchor[0], 2), round(anchor[1], 2)], sitHeight=round(unit * s, 2), sourceScale=s)
            if rec["view"] == "side":
                entry["facing"] = pet.get("side_facing", "left")
                if rec["play"] == "hold" and turn:
                    entry["exit"] = "reverse"        # gets up again and sits down before anything else
            entry["_box"] = (bbox(cells1[0]), bbox(cells1[-1]))
            built.append(entry)
            if st == "turn":
                # the app plays "turn-to-side" before a walk and "turn-to-sit" after it (same facing as the walk)
                entry.update(state="turn-to-side", transition=True)
                back = dict(entry, state="turn-to-sit", durations=list(reversed(meta["durations"])), _box=entry["_box"][::-1])
                for k in (1, 2):
                    cells, s, anchor = fit(frames[::-1], meta, k)
                    name = f"turn-to-sit{'' if k == 1 else '@2x'}.png"
                    sheet(cells, k, os.path.join(out, name)); back["sheet" if k == 1 else "sheet2x"] = name
                for k in (1, 2):
                    old = os.path.join(out, f"turn{'' if k == 1 else '@2x'}.png")
                    new = os.path.join(out, f"turn-to-side{'' if k == 1 else '@2x'}.png")
                    os.replace(old, new); entry["sheet" if k == 1 else "sheet2x"] = os.path.basename(new)
                built.append(back)
            report["actions"][st] = dict(grid=pick, frames=len(frames), ms=sum(meta["durations"]), unit=round(unit, 1), unit_from=how, steps=log, drawings=runs_of(where), **({"turn": shared} if shared else {}))
            if st == "turn":
                report["actions"]["turn-to-side"] = dict(drawings=runs_of(where)); report["actions"]["turn-to-sit"] = dict(drawings=runs_of(where[::-1]))
            print(f"{st:9s} {row:9s} {len(frames):3d} frames {sum(meta['durations']):6d} ms  sit-height {unit:.0f}px ({how})", flush=True)
        except Exception as e:  # one bad grid must not stop the rest
            report["skipped"][st] = "build failed: " + str(e)[-600:]
            print(f"{st:9s} FAILED: {str(e)[-300:]}", flush=True)
    # walk: frames made by walk_step.py / walk.py in work/walk (the side base's facing) and work/walk-<facing>
    paws, not_passed = {}, {}
    for wd in ("walk", "walk-left", "walk-right"):
        d = os.path.join(a.work, wd, "out")
        if not os.path.exists(os.path.join(d, "meta.json")) or (only and "walk" not in only) or a.no_walk:
            continue
        if whole:
            tell(len(todo) + walks.index(wd), len(todo) + len(walks), LABELS["walk"])
        try:
            meta = json.load(open(os.path.join(d, "meta.json")))
            frames = [load_rgba(os.path.join(d, f)) for f in sorted(os.listdir(d)) if f.endswith(".png")]
            facing = meta.get("facing", pet.get("side_facing", "left"))
            st = f"running-{facing}"
            verdict = check_walk.check(d)[0][1]              # judged again here, from the frames that would be packed
            if not verdict["ok"]:
                why = "; ".join(f["text"] for f in verdict["faults"])
                report["skipped"][st] = "did not pass check_walk.py: " + why; not_passed[st] = why
                print(f"{st:13s} NOT PACKED, it does not pass check_walk.py: {why}", flush=True); continue
            sb_path = os.path.join(a.work, "base-side.png" if wd == "walk" else f"base-side-{facing}.png")
            sb = load_rgba(sb_path) if os.path.exists(sb_path) else side_base
            bx0, by0, bx1, by1 = bbox(sb)
            # a walking body is longer than a standing one (legs reach out): take the height of the back instead
            hs = [bbox(f) for f in frames]
            stand_h = float(np.median([b[3] - b[1] for b in hs]))
            unit = float(pet.get("units", {}).get("walk", stand_h / stand_to_sit(pet)))
            entry = dict(state=st, frames=len(frames), durations=meta["durations"], play="loop", columns=COLS, cell=list(CELL), facing=facing)
            for k in (1, 2):
                cells, s, anchor = fit(frames, meta, k)
                name = f"{st}{'' if k == 1 else '@2x'}.png"; sheet(cells, k, os.path.join(out, name))
                entry["sheet" if k == 1 else "sheet2x"] = name
                if k == 2 and meta.get("paws"):          # where the paws are in the packed cells, turned to face right: check_walk.py reads them
                    w0 = frames[0].width
                    def at(x, y):
                        X = anchor[0] * 2 + ((w0 - 1 - x if facing == "left" else x) - meta["anchor_x"]) * 2 * s
                        return [round(CELL[0] * 2 - 1 - X if facing == "left" else X, 1), round(anchor[1] * 2 + (y - meta["ground_y"]) * 2 * s, 1)]
                    paws[st] = {w: [{q: at(*v) for q, v in f.items()} for f in meta["paws"][w]] for w in ("fore", "hind")}
                    if meta["paws"].get("tail"):
                        q = meta["paws"]["tail"]; paws[st]["tail"] = dict(drawn=q["drawn"], line=[at(*v) for v in q["line"]], r=round(q["r"] * 2 * s, 1))
                if k == 1:
                    entry.update(row=0, anchor=[round(anchor[0], 2), round(anchor[1], 2)], sitHeight=round(unit * s, 2), sourceScale=s,
                                 stridePx=round(float(meta["stride_px"]) * s, 2), _box=(bbox(cells[0]), bbox(cells[-1])))
            built.append(entry)
            report["actions"][st] = dict(grid=[wd], frames=len(frames), ms=sum(meta["durations"]), unit=round(unit, 1), unit_from="standing height")
            print(f"{st:13s} {wd:9s} {len(frames):3d} frames {sum(meta['durations']):6d} ms  stride {entry['stridePx']}px", flush=True)
        except Exception as e:
            report["skipped"]["walk " + wd] = "pack failed: " + str(e)[-400:]
    if whole:
        tell(len(todo) + len(walks), len(todo) + len(walks))
    walks = [e["facing"] for e in built if e["state"].startswith("running-")]
    if len(walks) == 1:
        report["other_direction"] = ("the app mirrors the one walk row for the other direction" +
                                     ("; pet.json says mirror=false (markings differ by side): run walk_step.py --facing "
                                      + ("right" if walks[0] == "left" else "left") + " to draw that side" if pet.get("mirror") is False else ""))
    if not any(e["state"] == "idle" for e in built) and rest_im is not None and (not only or "idle" in only):
        # no idle grid: a single frame of the base; the app adds breathing
        im = rest_im; b = bbox(im)
        meta = dict(anchor_x=foot_x(im), ground_y=b[3])
        frames_i = [im]
        bl = os.path.join(a.work, "grids", "blink2.png")
        if pet.get("eyes") and os.path.exists(bl):
            half, closed = blink_patches(im, cleaned(bl), pet["eyes"]); report["blink"] = "drawn (blink2), eye patches only"
            # a half-closed eye is easy to draw wrong (a flat lid reads as angry), and at blink speed it is not
            # missed: it is only used when pet.json says "blink_half": true after someone has looked at it
            frames_i = [im, half, closed, half] if pet.get("blink_half") else [im, closed]
        elif pet.get("eyes") and pet.get("blink") == "painted" and not chibi:
            sys.exit("\"blink\": \"painted\" is for the chibi style only: on real fur the painted lids are two flat patches that everybody sees. "
                     "Draw blink2, or keep idle8 with \"idle_parts\": [\"blink\"] (references/pet-json.md)")
        elif pet.get("eyes") and pet.get("blink") == "painted":
            half, closed = blink_frames(im, pet["eyes"]); report["blink"] = "painted by program (fallback)"
            frames_i = [im, half, closed, half]
        e = dict(state="idle", frames=len(frames_i), durations=[1600] + ([70] * 3 if len(frames_i) == 4 else [120] * (len(frames_i) - 1)), play="loop", columns=COLS, cell=list(CELL))
        for k in (1, 2):
            cells, s, anchor = fit(frames_i, meta, k)
            name = f"idle{'' if k == 1 else '@2x'}.png"; sheet(cells, k, os.path.join(out, name))
            e["sheet" if k == 1 else "sheet2x"] = name
            if k == 1:
                e.update(row=0, anchor=[round(anchor[0], 2), round(anchor[1], 2)], sitHeight=round((b[3] - b[1]) * s, 2), sourceScale=s)
        built.insert(0, e); report["actions"]["idle"] = dict(grid=[rest_src], frames=len(frames_i), single=True); report["skipped"].pop("idle", None)
    # an action whose first frame has the head lowered cannot be sized by its height: take the size from the other
    # sitting actions through the width of the haunches, which the head does not change
    others = [(u, w) for (_, u, w, hd) in sit_ref if not hd]
    for st, u, w, hd in sit_ref:
        if hd and others:
            unit = float(np.median([uo * w / wo for uo, wo in others]))
            e = next(x for x in built if x["state"] == st)
            e["sitHeight"] = round(unit * e["sourceScale"], 2)
            report["actions"][st].update(unit=round(unit, 1), unit_from="haunch width against the other sitting actions")
    for e in built:
        e.pop("sourceScale", None)
    # every action is shown at the same apparent size: scale relative to idle
    idle = next((e for e in built if e["state"] == "idle"), None)
    if idle:
        for e in built:
            e["scale"] = round(idle["sitHeight"] / e["sitHeight"], 4)
    tside = next((e for e in built if e["state"] == "turn-to-side"), None)
    for e in built:
        if e["state"].startswith("running-") and tside and tside.get("facing") == e.get("facing") and "scale" in e:
            tb, wb = tside["_box"][1], e["_box"][0]
            if "walk" not in pet.get("units", {}):      # same standing height as the frame the turn ends on
                e["scale"] = round(tside["scale"] * (tb[3] - tb[1]) / float(wb[3] - wb[1]), 4)
                e["sitHeight"] = round(idle["sitHeight"] / e["scale"], 2)
            off = (0.5 * (tb[0] + tb[2]) - tside["anchor"][0]) * tside["scale"]         # turn's last frame, from its anchor
            e["anchor"][0] = round(0.5 * (wb[0] + wb[2]) - off / e["scale"], 2)
            e.update(enter="turn-to-side", exit="turn-to-sit")
    for e in built:
        e.pop("_box", None)
    manifest = dict(format="deskpets-1", id=pid, displayName=pet["name"], description=pet.get("description", ""),
                    spritesheetPath=(idle or built[0])["sheet"] if built else "", spritesheet2xPath=(idle or built[0])["sheet2x"] if built else "",
                    cell=list(CELL), columns=COLS, rows=built)
    if pet.get("mirror") is False:
        manifest["mirror"] = False
    if idle and report["actions"]["idle"].get("single"):
        manifest["idle"] = dict(restFrame=0, breath=dict(periodMs=4000, scaleY=0.01))
        if idle["frames"] == 4:
            manifest["idle"].update(blinkFrames=[1, 2, 3], blinkFrameMs=70, blinkEveryMs=[3000, 7000])
        elif idle["frames"] == 2:
            manifest["idle"].update(blinkFrames=[1], blinkFrameMs=120, blinkEveryMs=[3000, 7000])
    # what this pet cannot do and why: the app tells the owner, so nothing is left out in silence
    have = {e["state"] for e in built}; missing = []
    for r in RECIPES:
        st = r["state"]
        if st in have or st == "idle" or (st == "turn" and ("turn-to-side" in have or st in left)) or not (st in WANTED or st in report["skipped"] and report["skipped"][st] != "no grid"):
            continue
        t = report["skipped"].get(st, "no grid")
        missing.append(dict(state=st, why="not_drawn" if t.startswith("no grid") else "not_passed" if st in left else "build_failed", detail=left.get(st, t)[:300]))
    if not any(st.startswith("running-") for st in have) and not chibi:
        cj = os.path.join(a.work, "walk", "check.json"); old = json.load(open(cj)) if os.path.exists(cj) else {}
        t = left.get("walk") or "; ".join(not_passed.values()) or "; ".join(f["text"] for f in old.get("faults", []))
        missing.append(dict(state="walk", why="not_passed" if t else "not_drawn", detail=(t or "no finished walk in the work folder")[:600]))
    elif chibi:
        missing.append(dict(state="walk", why="not_supported", detail="the chibi style has no walk yet"))
    manifest["missing"] = missing
    if not only:                                         # sheets of an earlier build whose action is left out now: the app would copy them too
        used = {e[k] for e in built for k in ("sheet", "sheet2x") if e.get(k)} | {manifest["spritesheetPath"], manifest["spritesheet2xPath"]}
        for f in sorted(os.listdir(out)):
            if f.endswith(".png") and f not in used:
                os.remove(os.path.join(out, f))
    qp = os.path.join(out, "quality.json"); was = json.load(open(qp)) if os.path.exists(qp) else {}; seen = was.get("review") or was.get("earlier")
    json.dump(dict(paws=paws, **({"earlier": seen} if seen else {})), open(qp, "w"), ensure_ascii=False)      # a new build: the review is not that of this pack any more. What it said about an action that comes out exactly as it was still holds (review.py)
    json.dump(manifest, open(os.path.join(out, "pet.json"), "w"), ensure_ascii=False, indent=1)
    json.dump(report, open(os.path.join(out, "build-report.json"), "w"), ensure_ascii=False, indent=1)
    if not a.keep_proc:
        shutil.rmtree(tmp, ignore_errors=True)
    print("wrote", os.path.join(out, "pet.json"), "actions:", [e["state"] for e in built], "skipped:", report["skipped"])
    if left:                                             # nothing remembers this choice: a build without it packs the action again, fault and all
        print("left out: " + ", ".join(left) + ". Every later build has to name them again, or they come back: --leave-out " + " ".join(f'{k}="..."' for k in left), flush=True)
    if missing:
        print("missing, and written into pet.json for the owner to see:", ", ".join(f"{x['state']} ({x['why']})" for x in missing))


if __name__ == "__main__":
    main()
