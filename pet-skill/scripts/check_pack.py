#!/usr/bin/env python3
"""Check a packed pet folder against the DunDun "deskpets-1" layout, reading it the way the app does, and
optionally render a preview video from the packed files only.

  python3 check_pack.py <out_dir>/<id> [--final] [--preview preview.mp4] [--bg light|dark] [--height 200]

"errors": the app cannot load or show the pet.
"faults": it loads, but a person would see something wrong: a walk that does not pass check_walk.py, a see-through double
of the pet, a pet that never blinks, a pinprick hole in the coat, a pet that shrinks or grows from one frame to the next, a jump when an action begins or ends.
"must_look": a walk that is only a little over a limit in one or two frames: it stops nothing by itself, but the reviewer has to answer for it.
"warnings": frames you must look at in the review (scripts/review.py puts them on its form).
--final: also asks for the review.  A pack may be handed over only when this prints "deliver": true.
Exit code: 0 good, 1 errors, faults or (with --final) no passed review of exactly this pack.
"""
import argparse, json, os, subprocess, sys
import numpy as np
from PIL import Image

Image.MAX_IMAGE_PIXELS = None            # our own sheets; a long row at 2x is above Pillow's warning size
sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "lib"))
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from blink import shut_frames  # noqa: E402
from smear import pinholes, smear  # noqa: E402
import check_walk, review  # noqa: E402

# Limits: between packs that were accepted and frames that were refused (references/examples.md)
GHOST, GHOST_LOOK = 1.6, 1.0      # see-through patches, % of the pet: 1.5 is hardly seen, at 2.4 two paws fade into each other
TALLER, WIDER, JUMP = 0.22, 0.40, 0.45   # change of size between two frames: height, width, height in a jump; a tail that comes out from behind the body makes 0.36 wider
CUT_FLAT = 0.32                   # the lowest row of the pet against its width: paws and a haunch on the ground reach 0.22, a pet cut 2% above the ground 0.35
CUT_STEEP = 0.95                  # ... and the second row from below against the fourth: toes and a tail along the ground can be wide below, but they are
                                  # round and get wider upwards (up to 0.91); where the picture was cut off, all rows are as wide (0.99 to 1)
RESERVED = {"idle", "running-right", "running-left", "waving", "jumping", "failed", "waiting", "running", "review"}
ap = argparse.ArgumentParser()
ap.add_argument("dir"); ap.add_argument("--preview"); ap.add_argument("--bg", default="light"); ap.add_argument("--height", type=int, default=200)
ap.add_argument("--final", action="store_true", help="the pack is to be handed over: a passed review is needed too")
a = ap.parse_args()
m = json.load(open(os.path.join(a.dir, "pet.json")))
err, warn, fault = [], [], []
for k in ("id", "displayName", "spritesheetPath", "cell", "columns", "rows"):
    if k not in m:
        err.append(f"pet.json: missing {k}")
if "mirror" in m and not isinstance(m["mirror"], bool):
    err.append("mirror must be true or false")
states = [r.get("state") for r in m.get("rows", [])]
if "idle" not in states:
    err.append("no idle row (required)")
if "waiting" not in states:
    fault.append("no waiting row: a pet that cannot show that it waits for its owner is not handed over. Draw it again")
if len(states) != len(set(states)):
    err.append("a state appears twice")
rows, size = [], {}


def first_last(im, r, cell, cols):
    out = []
    for i in (0, r["frames"] - 1):
        x, y = (i % cols) * cell[0], (r.get("row", 0) + i // cols) * cell[1]
        bb = im.crop((x, y, x + cell[0], y + cell[1])).getchannel("A").point(lambda v: 255 if v > 16 else 0).getbbox()
        out.append((bb[2] - bb[0], bb[3] - bb[1]) if bb else (0, 0))
    return out


for r in m.get("rows", []):
    st = r.get("state", "?")
    cell = r.get("cell", m.get("cell")); cols = r.get("columns", m.get("columns"))
    sheet = r.get("sheet", m.get("spritesheetPath"))
    n = r.get("frames", 0)
    if len(r.get("durations", [])) != n:
        err.append(f"{st}: {n} frames but {len(r.get('durations', []))} durations")
    if any(d <= 0 for d in r.get("durations", [])):
        err.append(f"{st}: a duration is not positive")
    if r.get("play", "once") not in ("once", "loop", "hold"):
        err.append(f"{st}: play must be once, loop or hold")
    if "facing" in r and r["facing"] not in ("left", "right"):
        err.append(f"{st}: facing must be left or right")
    ims = {}
    for key, k in ((sheet, 1), (r.get("sheet2x", m.get("spritesheet2xPath") if "sheet" not in r else None), 2)):
        if not key:
            continue
        p = os.path.join(a.dir, key)
        if not os.path.exists(p):
            err.append(f"{st}: sheet {key} not found"); continue
        im = Image.open(p)
        need_rows = r.get("row", 0) + -(-n // cols)
        if im.mode != "RGBA":
            err.append(f"{st}: {key} has no alpha channel")
        if im.width != cols * cell[0] * k or im.height < need_rows * cell[1] * k:
            err.append(f"{st}: {key} is {im.size}, needs {cols * cell[0] * k} wide and at least {need_rows * cell[1] * k} high")
        ims[k] = im
    ax, ay = r.get("anchor", [None, None])
    if ax is None or not (0 <= ax <= cell[0] and 0 <= ay <= cell[1]):
        err.append(f"{st}: anchor {r.get('anchor')} outside the cell")
    if 1 in ims and not err:
        im = ims[1].convert("RGBA")
        for i in (0, n - 1):
            x, y = (i % cols) * cell[0], (r.get("row", 0) + i // cols) * cell[1]
            c = im.crop((x, y, x + cell[0], y + cell[1]))
            bb = c.getchannel("A").point(lambda v: 255 if v > 16 else 0).getbbox()
            if bb is None:
                err.append(f"{st}: frame {i} is empty")
            elif bb[0] == 0 or bb[1] == 0 or bb[2] == cell[0] or bb[3] == cell[1]:
                warn.append(f"{st}: frame {i} touches the edge of its cell")
    if 1 in ims and not err:
        # joins: no frame may be much wider or taller than the one before it
        prev = None
        for i in range(n):
            x, y = (i % cols) * cell[0], (r.get("row", 0) + i // cols) * cell[1]
            bb = im.crop((x, y, x + cell[0], y + cell[1])).getchannel("A").point(lambda v: 255 if v > 16 else 0).getbbox()
            if bb and prev:
                dw, dh = (bb[2] - bb[0]) / (prev[2] - prev[0]) - 1, (bb[3] - bb[1]) / (prev[3] - prev[1]) - 1
                if abs(dw) > WIDER or abs(dh) > (TALLER if st != "jumping" else JUMP):
                    fault.append(f"{st}: from frame {i - 1} to {i} the pet changes size at once ({dw:+.0%} wide, {dh:+.0%} high): a pose in between is missing. "
                                 "Draw the action again with that moment spread over more frames, or build again with --leave-out")
                elif abs(dw) > 0.12 or (abs(dh) > 0.12 and st != "jumping"):
                    warn.append(f"{st}: frame {i} changes size by {dw:+.0%} wide, {dh:+.0%} high against the frame before (look at this join)")
            prev = bb or prev
        size[st] = (first_last(im, r, cell, cols), r.get("scale", 1.0), r.get("play", "once"), r.get("facing"))
    if st not in RESERVED and not r.get("transition"):
        warn.append(f"{st}: not a reserved state, the app plays it as a random idle action")
    rows.append((r, cell, cols, ims.get(1)))


def silhouette(r, cell, cols, im, i, H=160):
    """Frame i as the app shows it: scaled so that the sitting pet is H tall, standing point at a fixed place."""
    x, y = (i % cols) * cell[0], (r.get("row", 0) + i // cols) * cell[1]
    k = H / r["sitHeight"]; c = im.crop((x, y, x + cell[0], y + cell[1])).getchannel("A")
    c = c.resize((round(cell[0] * k), round(cell[1] * k)), Image.BILINEAR)
    out = Image.new("L", (5 * H, 3 * H), 0); out.paste(c, (round(2.5 * H - r["anchor"][0] * k), round(2.2 * H - r["anchor"][1] * k)))
    return np.asarray(out) > 128


def alike(a, b, reach=6):
    """Overlap of two silhouettes (1 = the same), forgiving a few pixels of breathing or rounding."""
    return max(float((a & np.roll(b, d, 1)).sum()) / max(1, float((a | np.roll(b, d, 1)).sum())) for d in range(-reach, reach + 1, 2))


if not err:
    for r, cell, cols, im in rows:                      # see-through doubles
        p2 = r.get("sheet2x"); big = Image.open(os.path.join(a.dir, p2)).convert("RGBA") if p2 else im.convert("RGBA")
        k = 2 if p2 else 1; w, h = cell[0] * k, cell[1] * k
        spots = {}
        for x, y in pinholes(np.asarray(big.getchannel("A"))):
            spots.setdefault((y // h - r.get("row", 0)) * cols + x // w, []).append((x % w, y % h))
        # a gap between two paws is there for several frames at the same place; a hole in the coat is not
        dots = sorted(i for i, p in spots.items() if 0 <= i < r["frames"] and any(
            all(abs(x - u) + abs(y - v) > 12 for n in (i - 1, i + 1) for u, v in spots.get(n, [])) for x, y in p))
        if dots:
            fault.append(f"{r['state']}: a hole the size of a pinprick in the coat in frame " + ", ".join(map(str, dots[:12])) + ": a dot flashes up there")
        n_px = max(3, round(4 * r.get("sitHeight", 180) * k / 450))
        v = [smear(big.crop(((i % cols) * w, (r.get("row", 0) + i // cols) * h, (i % cols + 1) * w, (r.get("row", 0) + i // cols + 1) * h)), n_px)
             for i in range(r["frames"])]                # against the frames around it: long fur is see-through all the time
        near = [float(np.median(v[max(0, i - 5):i + 6])) for i in range(len(v))]
        more = [(i, round(x, 1), x - near[i]) for i, x in enumerate(v) if x - near[i] > max(GHOST_LOOK, 0.25 * near[i])]  # a lifted feathered tail adds some
        bad = [(i, x) for i, x, d in more if d > max(GHOST, 0.25 * near[i])]
        if len(more) > len(bad):
            warn.append(f"{r['state']}: a little see-through in frame " + ", ".join(f"{i} ({x}%)" for i, x, d in more if (i, x) not in bad))
        if bad:
            fault.append(f"{r['state']}: see-through patches in frame " + ", ".join(f"{i} ({v}%)" for i, v in bad[:12]) + ": two poses mixed")
        flat = []                                        # feet that end in a straight line: the picture was cut off below
        al = np.asarray(big.getchannel("A"))
        for i in range(r["frames"]):
            c = al[(r.get("row", 0) + i // cols) * h:(r.get("row", 0) + i // cols + 1) * h, (i % cols) * w:(i % cols + 1) * w]
            ys = np.nonzero((c > 128).any(axis=1))[0]
            row = lambda up: int((c[max(0, ys.max() - up)] > 200).sum())
            if len(ys) and row(0) > CUT_FLAT * (c > 128).any(axis=0).sum() and row(1) >= CUT_STEEP * row(3):
                flat.append(i)
        if flat:
            fault.append(f"{r['state']}: the pet ends below in a straight line in frame " + ", ".join(map(str, flat[:12])) + (", ..." if len(flat) > 12 else "")
                         + ": its feet are cut off. This is no fault of the drawing and drawing it again does not mend it: tell the maker of the skill")
        if r["state"] == "idle":
            shut = shut_frames([big.crop(((i % cols) * w, (r.get("row", 0) + i // cols) * h, (i % cols + 1) * w, (r.get("row", 0) + i // cols + 1) * h)) for i in range(r["frames"])])
            if not shut:
                fault.append("idle: the eyes are never shut, the pet stares. Look at frames 2 to 4 of grids/idle8.png: eyes open there: draw it again (redraw.py, --fix no-blink); "
                             "eyes shut there: the program lost the blink. A pet without idle8 gets its blink from blink2 (references/pet-json.md)")
            open_again = [i + 1 for i in shut if i + 1 not in shut and i + 2 in shut and r["durations"][i + 1] < 80]
            if open_again:
                fault.append(f"idle: in the middle of a blink the eyes are open for one frame ({', '.join(map(str, open_again))}): they flicker")
    byname = {r["state"]: (r, cell, cols, im) for r, cell, cols, im in rows}
    if "idle" in byname and byname["idle"][0].get("sitHeight"):
        rest = silhouette(*byname["idle"], 0)
        for st, (r, cell, cols, im) in byname.items():
            if st == "idle" or not r.get("sitHeight") or (st in m.get("transitions", []) or r.get("transition")) and not st.startswith("turn-to-"):
                continue
            ends = []                                   # which ends meet quiet sitting in the app
            if not (st.startswith("running-") or st.startswith("turn-to-sit") or r.get("enter")):
                ends.append(("begins", 0))
            if r.get("play", "once") != "hold" and not (st.startswith("running-") or st.startswith("turn-to-side") or r.get("exit")):
                ends.append(("ends", r["frames"] - 1))
            for word, i in ends:
                v = alike(rest, silhouette(r, cell, cols, im, i))
                if v < 0.88:
                    fault.append(f"{st}: {word} in another pose or size than quiet sitting ({v:.0%} overlap): the pet jumps there")
            if r.get("play") == "hold" and not r.get("exit"):
                fault.append(f"{st}: stays in its last pose and has no exit: the pet jumps back to sitting")
if "idle" in size:
    (iw, ih), isc = size["idle"][0][0], size["idle"][1]
    for st, (fl, sc, play, facing) in size.items():
        if st == "idle" or facing:   # side actions do not join quiet sitting directly
            continue
        for which, (w, h) in zip(("first", "last"), fl):
            if play == "hold" and which == "last":
                continue
            dw, dh = w * sc / (iw * isc) - 1, h * sc / (ih * isc) - 1
            if abs(dw) > 0.08 or abs(dh) > 0.08:
                warn.append(f"{st}: its {which} frame is {dw:+.0%} wide, {dh:+.0%} high against quiet sitting (visible jump when it joins)")
    if any(f for (_, _, _, f) in size.values()) and "turn-to-side" not in size:
        warn.append("side-view actions but no turn row: sitting will cut hard to the side view")
for s in ("waving", "waiting", "running", "failed", "jumping", "review"):
    if s not in states:
        warn.append(f"no {s} row")
walks = check_walk.check(a.dir) if not err else []
must = []                                                # only a little over a limit: the reviewer has to answer (review.py, "must_look")
for st, r, _ in walks:
    must += [dict(action=st, frames=f["frames"], what=f["text"]) for f in r["must_look"]]
    fault += [f"{st}: {f['text']}" + (f" (frames {f['frames']})" if len(f["frames"]) < 24 else "") for f in r["faults"]]
    warn += [f"{st}: {t}" for t in r["look_at"]]
    if not r["measured"]["paws_known"]:
        warn.append(f"{st}: no paw positions in quality.json: swing, size of lifted legs and slant of the paws were not measured")
if not any(s in states for s in ("running-right", "running-left")):
    (warn if any(x.get("state") == "walk" for x in m.get("missing", [])) else fault).append(
        "no walk row, and pet.json does not say so under \"missing\": the owner would not be told" if not m.get("missing") else "no walk: pet.json tells the owner")
rev, why = review.state(a.dir) if not err else (None, "the pack has errors")
res = dict(ok=not err, passed=not err and not fault, states=states, missing=m.get("missing", []), errors=err, faults=fault, must_look=must, warnings=warn, review=why)
if a.final:
    res["deliver"] = res["passed"] and rev is not None
print(json.dumps(res, ensure_ascii=False, indent=1))
if a.preview and not err:
    H = a.height
    bg = (244, 245, 247) if a.bg == "light" else (34, 36, 42)
    tiles = []
    for r, cell, cols, im in rows:
        k = H / r["sitHeight"] if r.get("sitHeight") else r.get("scale", 1.0)
        if not r.get("sitHeight"):
            k = r.get("scale", 1.0)
        else:
            k = r.get("scale", 1.0) * H / next(x[0]["sitHeight"] for x in rows if x[0]["state"] == "idle")
        tw, th = round(cell[0] * k), round(cell[1] * k)
        fr = []
        for i in range(r["frames"]):
            x, y = (i % cols) * cell[0], (r.get("row", 0) + i // cols) * cell[1]
            fr.append(im.crop((x, y, x + cell[0], y + cell[1])).convert('RGBa').resize((tw, th), Image.LANCZOS).convert('RGBA'))
        tiles.append(dict(fr=fr, dur=r["durations"], ax=r["anchor"][0] * k, ay=r["anchor"][1] * k, name=r["state"], play=r.get("play", "once")))
    for t in tiles:                                    # cut away the empty part of the cells
        bb = [f.getchannel("A").getbbox() or (0, 0, 1, 1) for f in t["fr"]]
        x0, y0 = min(b[0] for b in bb), min(b[1] for b in bb); x1, y1 = max(b[2] for b in bb), max(b[3] for b in bb)
        t["fr"] = [f.crop((x0, y0, x1, y1)) for f in t["fr"]]; t["ax"] -= x0; t["ay"] -= y0
    left = int(max(t["ax"] for t in tiles)) + 10
    tw = left + int(max(t["fr"][0].width - t["ax"] for t in tiles)) + 10
    up = int(max(t["ay"] for t in tiles)) + 26
    th = up + int(max(0, max(t["fr"][0].height - t["ay"] for t in tiles))) + 8
    per = min(5, len(tiles)); nrow = -(-len(tiles) // per)
    W, Hh = tw * per + (tw * per) % 2, th * nrow + (th * nrow) % 2
    T = min(12000, max(sum(t["dur"]) for t in tiles)); tick = 40
    from PIL import ImageDraw
    os.makedirs(os.path.dirname(os.path.abspath(a.preview)), exist_ok=True)
    import shutil
    ff = shutil.which("ffmpeg")
    if not ff:
        try:
            import imageio_ffmpeg
            ff = imageio_ffmpeg.get_ffmpeg_exe()
        except Exception:
            print("no ffmpeg on this machine: the pack was checked, only the preview video is missing", file=sys.stderr); sys.exit(0 if res.get("deliver", res["passed"]) else 1)
    proc = subprocess.Popen([ff, "-y", "-loglevel", "error", "-f", "rawvideo", "-pix_fmt", "rgb24", "-s", f"{W}x{Hh}", "-r", "25",
                             "-i", "-", "-pix_fmt", "yuv420p", "-crf", "20", a.preview], stdin=subprocess.PIPE)
    for t in range(0, T, tick):
        f = Image.new("RGBA", (W, Hh), bg + (255,)); d = ImageDraw.Draw(f)
        for j, tl in enumerate(tiles):
            ox, oy = (j % per) * tw, (j // per) * th
            tot = sum(tl["dur"]); tt = t % tot if tl["play"] == "loop" else min(t % (tot + 1200), tot - 1)
            acc = 0
            for i, du in enumerate(tl["dur"]):
                acc += du
                if tt < acc:
                    break
            d.text((ox + 8, oy + 6), f"{tl['name']} ({tl['play']})", fill=(120, 125, 135))
            d.line([(ox + 12, oy + up + 1), (ox + tw - 12, oy + up + 1)], fill=(128, 128, 128))
            f.alpha_composite(tl["fr"][i], (int(ox + left - tl["ax"]), int(oy + up - tl["ay"])))
        proc.stdin.write(f.convert("RGB").tobytes())
    proc.stdin.close(); proc.wait()
    print("preview", a.preview, (W, Hh), T, "ms")
sys.exit(0 if res.get("deliver", res["passed"]) else 1)
