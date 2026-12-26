#!/usr/bin/env python3
"""Walk, step 2: build the walk cycle from a registered pose bank and its checked paw labels.

  python3 walk.py <bank_dir> <paws.json> <out_dir> --letters AB [--facing left|right]
                  [--canon A4] [--frames 24] [--forekeys A0,B3,...] [--hindkeys ...] [--no-rig]

<bank_dir>  NN.png + meta.json from lib/rows.py (8 frames per grid, grids in the order of --letters)
<paws.json> the four paws of every frame, in the bank's own pixels (see references/walk.md)
--facing    which way the pet looks in the bank.  The builder works facing right: a left-facing bank is mirrored,
            built, and mirrored back, so the result faces the same way as the drawings.
A pair of paws is only used where paws.json says which of the two is the near leg's ("near"): every drawing stands for one
half of the stride only, also when all four legs look the same.
--set-fore, --set-hind   the drawing of single frames of the finished walk: "19:E4,20:E5+G7" (A+B = the picture half way
            between two drawings).  --not-fore, --not-hind: drawings to leave out, "E3,C6".
--canon     the drawing whose upper body, head and tail are shown in every frame (default: the one standing
            most squarely)

Nothing is typed in per pet: leg roots, the seam between front and hind half, the head box, the tail line,
stride length and landing points are measured from the labels and the reference drawing (lib/walk/measure.py).
Writes <out_dir>/NNN.png, meta.json (with stride_px and the measured numbers) and prints a JSON report;
exit code 1 when a standing paw leaves the ground line or the stride has a gap no drawing covers.
"""
import argparse, json, os, sys, time
import numpy as np
from PIL import Image

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(HERE, "lib", "walk")); sys.path.insert(0, os.path.join(HERE, "lib"))
import gait, measure, walk_rig  # noqa: E402

ap = argparse.ArgumentParser()
ap.add_argument("bank"); ap.add_argument("paws"); ap.add_argument("out")
ap.add_argument("--letters", required=True); ap.add_argument("--facing", default="right", choices=["left", "right"])
ap.add_argument("--canon"); ap.add_argument("--frames", type=int, default=24)
ap.add_argument("--not-fore", default=""); ap.add_argument("--not-hind", default="")     # drawings to leave out, e.g. E3,C6
ap.add_argument("--set-fore", default=""); ap.add_argument("--set-hind", default="")     # the drawing of single frames, e.g. 19:E4,20:E5+I7 (half way between two)
ap.add_argument("--forekeys"); ap.add_argument("--hindkeys"); ap.add_argument("--no-rig", action="store_true")
ap.add_argument("--max-rms", type=float, default=16.0); ap.add_argument("--k", type=float, default=1.4)
ap.add_argument("--reach", type=float, default=1.0)      # the length of the steps against the longest ones that were drawn
ap.add_argument("--measure-only", action="store_true")
ap.add_argument("--cast-only", action="store_true")      # which drawing each frame would get, and no walk: walk_tune.py asks before it builds
a = ap.parse_args()

frames, m = gait.load_proc(a.bank)
per = len(frames) // len(a.letters)
names = [f"{s}{i}" for s in a.letters for i in range(per)]
labels = {k: v for k, v in json.load(open(a.paws)).items() if k in names}
W, H = m["canvas"]
ground = float(m["ground_y"])
flip = a.facing == "left"
if flip:
    frames = [np.ascontiguousarray(f[:, ::-1]) for f in frames]
    for v in labels.values():
        for w in ("fore", "hind"):
            v[w] = [[W - 1 - p[0]] + list(p[1:]) for p in v.get(w, [])]

# the builder's tolerances are pixels on a body about 480 px long: bring any other size to that
ys, xs = np.nonzero(frames[0][..., 3] > 128)
body = float(xs.max() - xs.min())
scale = 1.0
if not (400 <= body <= 620):
    scale = 500.0 / body
    W, H = int(round(W * scale)), int(round(H * scale))
    frames = [np.asarray(Image.fromarray(f).resize((W, H), Image.LANCZOS)) for f in frames]
    ground = float(round(ground * scale))
    for v in labels.values():
        for w in ("fore", "hind"):
            v[w] = [[p[0] * scale, p[1] * scale] + list(p[2:]) for p in v.get(w, [])]
        if "ground" in v:
            v["ground"] = v["ground"] * scale


def planted(p, own):
    return (len(p) > 2 and p[2] == "p") or (not (len(p) > 2 and p[2] == "a") and p[1] >= own - 5)


# which paw of a pair is the near leg's.  Where paws.json does not say: the lifted one when exactly one is
# lifted, the front one when both stand.
full = {}
for nm in names:
    v = labels.get(nm)
    if not v:
        continue
    v = dict(v); near = dict(v.get("near") or {})
    own = float(v.get("ground", ground))
    for w in ("fore", "hind"):
        pw = v.get(w) or []
        if len(pw) != 2:
            v[w] = []; near.pop(w, None); continue
    v["near"] = near
    full[nm] = v
bank_frames, bank_names = list(frames), list(names)


def squareness(nm):
    v = full.get(nm)
    if not v or len(v["fore"]) != 2 or len(v["hind"]) != 2:
        return -1e9
    own = float(v.get("ground", ground))
    return sum(1.0 if planted(p, own) else -(own - p[1]) / 30.0 for w in ("fore", "hind") for p in v[w])


# the reference drawing: the one standing most squarely; among the ten best, one whose tail hangs free is preferred
canon, ms = None, None
for nm in ([a.canon] if a.canon else sorted(names, key=squareness, reverse=True)[:10]):
    x = measure.measure(frames[names.index(nm)], full, ground, canon=nm)
    if ms is None or x["geom"]["tail"]:
        canon, ms = nm, x
    if x["geom"]["tail"]:
        break
ci = bank_names.index(canon)
mo, g = ms["model"], ms["geom"]
if a.reach != 1.0:                                       # shorter steps, around the same middle of the stance
    mo.update(L=mo["L"] * a.reach, land={k: v - 0.5 * mo["stance"][k] * (1 - a.reach) for k, v in mo["land"].items()})
report = dict(canon=canon, facing=a.facing, scaled_by=round(scale, 3), stride_px=round(mo["L"] / scale, 1),
              model=dict(L=round(mo["L"], 1), land={k: round(v, 1) for k, v in mo["land"].items()},
                         beta={k: round(v, 3) for k, v in mo["beta"].items()}),
              geom=dict(root={k: [round(x) for x in v] for k, v in g["root"].items()}, seam=round(g["seam"]),
                        head_box=list(g["head_box"]), tail=[[round(x), round(y)] for x, y in g["tail"]] if g["tail"] else None),
              warnings=list(ms["report"]))
if a.measure_only:
    print(json.dumps(report, ensure_ascii=False, indent=1)); sys.exit(0)

geom = gait.Geom.measured(g, ground, (W, H))
bank = gait.Bank(bank_frames, geom, overrides=full, names=bank_names); bank.keep = os.path.dirname(os.path.abspath(a.bank))
model = gait.Model(L=mo["L"], beta=mo["beta"], land=mo["land"], lift=mo["lift"])
rig = rig_no_tail = None
if not a.no_rig:
    rig, rig_no_tail = (walk_rig.make(size=(W, H), ground=ground, k=a.k, tail=geom.tail or None, head_back=1.5, nod=1.0,
                                      X=ms["X"], Y=ms["Y"], sway=on,
                                      lean={w: walk_rig.leaning(model, w) for w in ("fore", "hind")}) for on in (bool(geom.tail), False))
log = (lambda *x: print(*x, file=sys.stderr)) if os.environ.get("WALK_LOG") else (lambda *x: None)
model.swing_room = gait.LONG_LEGS
model.cast = {}
keys = {}
for w, want in (("fore", a.forekeys), ("hind", a.hindkeys)):
    ents = [e for e in bank.entries(model, w) if e["name"] not in (a.not_fore if w == "fore" else a.not_hind).split(",")]
    if want:
        by = {e["name"]: e for e in ents}
        keys[w] = sorted([by[n] for n in want.split(",")], key=lambda e: e["phi"])
    else:
        fixed = {int(q.split(":")[0]): q.split(":")[1] for q in (a.set_fore if w == "fore" else a.set_hind).split(",") if q}
        if w == "fore":                                  # frames are counted as in the finished walk
            fixed = {(j - a.frames // 4) % a.frames: n for j, n in fixed.items()}
        model.cast[w], cost = gait.cast_frames(bank, model, ents, w, a.max_rms, a.frames, fixed=fixed, extra=gait.dull_paws(bank, w, log=log))
        flat = [e for c in model.cast[w] for e in (c if isinstance(c, tuple) else (c,))]
        keys[w] = sorted({e["name"]: e for e in flat}.values(), key=lambda e: e["phi"])
    report[w] = dict(labelled=len(ents), used=[e["name"] for e in keys[w]], dropped_for_fit=sum(e["rms"] > a.max_rms for e in ents))
    report[w]["pool"] = [[e["name"], round(e["phi"], 4)] for e in sorted(ents, key=lambda e: e["phi"]) if e["rms"] <= a.max_rms]
    ph = sorted(e["phi"] for e in keys[w])
    gap = max([(ph[(i + 1) % len(ph)] - ph[i]) % 1.0 for i in range(len(ph))]) if len(ph) > 1 else 1.0
    report[w]["largest_gap"] = round(gap, 3)
    if w in model.cast:
        report[w]["frames"] = ["+".join(e["name"] for e in (c if isinstance(c, tuple) else (c,))) for c in model.cast[w]]; report[w]["cost"] = round(cost, 1)
    if len(ph) > 1:                                   # where it is, in pair phase (time since the near leg landed)
        i = max(range(len(ph)), key=lambda i: (ph[(i + 1) % len(ph)] - ph[i]) % 1.0)
        report[w]["gap_from_to"] = [round(ph[i], 3), round(ph[(i + 1) % len(ph)], 3)]
    if len(ph) < 4 or gap > 0.2:
        report["warnings"].append(f"{w} legs: the drawings leave {gap:.2f} of the stride uncovered "
                                  f"({len(ph)} usable): draw one more grid for that part, or use the fallback")
    P = [gait.pair_plan(bank, model, keys[w], j / a.frames, w)[5] for j in range(a.frames)]
    back = [(j, leg) for leg, off in (("near", 0.0), ("far", 0.5)) for j in range(a.frames)
            if min(model.leg((j / a.frames + off) % 1.0, w)[1], model.leg(((j + 1) / a.frames + off) % 1.0, w)[1]) > 0
            and P[(j + 1) % a.frames][leg][0] < P[j][leg][0] - 3]
    report[w]["swing_goes_back"] = back
    if back:
        report["warnings"].append(f"{w} legs: a lifted paw travels backwards for a moment (frame of the pair, leg: {back}): "
                                  "it will be seen as a stutter; draw one more grid for that part")
if a.cast_only:
    print(json.dumps(report, ensure_ascii=False)); sys.exit(0)
t0 = time.time()
out, info = gait.build(bank, model, n_frames=a.frames, canon_index=ci, rig=rig, rig_no_tail=rig_no_tail, k=a.k, keys=keys,
                       skip=dict(fore=[], hind=[]), tail_zone=16.0, log=log)
misses = gait.contact_report(out, model, ground)
report["feathered_tail"] = info["plume"]
report["seconds"] = round(time.time() - t0)
report["standing_paws_off_ground"] = [(j, leg, x, round(float(d), 1)) for j, leg, x, d in misses]
if flip:
    out = [np.ascontiguousarray(f[:, ::-1]) for f in out]
ax = float(m["anchor_x"]) * scale
meta = dict(state="walk", canvas=[W, H], anchor_x=(W - 1 - ax) if False else ax, ground_y=ground, facing=a.facing,
            stride_px=mo["L"], model=report["model"], measured=report["geom"], keys=info["keys"], canon=canon, paws=dict(info["paws"], **({"tail": info["tail"]} if info["tail"] else {})))
gait.save(out, a.out, meta, tick=40)
# A paw that has only just landed (first two frames of its stand) may still be coming down: 2% of the stride there,
# which is about 2 px in the app.  Later in the stand it carries the body, and more than 3 px (1.5% of a long stride) shows as floating.
LAND = {"near hind": 0.0, "far hind": 0.5, "near fore": 0.25, "far fore": 0.75}


def allowed(j, leg):
    return max(3.0, 0.02 * mo["L"]) if ((j / a.frames - LAND[leg]) % 1.0) < 1.99 / a.frames else max(3.0, 0.015 * mo["L"])


bad = [x for x in misses if not abs(x[3]) <= allowed(x[0], x[1])]
report["standing_paws_too_far"] = len(bad)
report["ok"] = not bad and not any("uncovered" in s for s in report["warnings"])
print(json.dumps(report, ensure_ascii=False, indent=1))
sys.exit(0 if report["ok"] else 1)
