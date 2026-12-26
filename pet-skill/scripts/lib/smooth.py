"""Turn a row of key poses into a smooth animation by adding in-between frames (RIFE).

Usage:
    python3 smooth.py <proc_dir>/<state> <out_dir>/<state> <plan.json | preset>

A plan is a JSON object:
    {"loop": true, "tick": 40,
     "steps": [{"key": 0, "hold": 600, "move": 200, "ease": "inout"}, ...]}
Each step rests on key frame `key` for `hold` ms and then travels to the next step's key
in `move` ms (in-betweens every `tick` ms). With loop=true the last step travels back to
the first; with loop=false the last step only holds. "move": 0 is a hard cut.
"skip_middle": true leaves out the in-betweens half way, which are the first to come out doubled.
"leave": [0.5] leaves out the in-between at that part of the way (as planned, before any easing is changed): the one a review found doubled.
"sway": {"key": 6, "reach": 0.35, "move": 280} (after the hold): goes 35 % of the way toward key 6 and back, in 280 ms. A waving
paw swings through poses close to a drawn one this way and never through the half-way ones.
"comp": true takes the travel of the whole body out before interpolating (jumps).
Presets: "cycle:<ms per frame>:<in-betweens per gap>" plays all keys in order as an even loop.
"""
from __future__ import annotations

import json
import os
import sys

import numpy as np
from PIL import Image

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import interp  # noqa: E402
import smear  # noqa: E402


def ease(n: int, kind: str):
    xs = [(i + 1) / (n + 1) for i in range(n)]
    if kind == "linear":
        return xs
    if kind == "in":
        return [x * x for x in xs]
    if kind == "out":
        return [1 - (1 - x) ** 2 for x in xs]
    return [x * x * (3 - 2 * x) for x in xs]  # inout


def load_keys(d: str):
    names = sorted(f for f in os.listdir(d) if f.endswith(".png"))
    keys = [Image.open(os.path.join(d, n)).convert("RGBA") for n in names]
    meta = json.load(open(os.path.join(d, "meta.json")))
    w = None
    if os.path.exists(os.path.join(d, "static_w.pgm")):
        w = np.asarray(Image.open(os.path.join(d, "static_w.pgm"))).astype(np.float32) / 255.0
    return keys, meta, w


def pin_static(frame: Image.Image, ref: Image.Image, w: np.ndarray) -> Image.Image:
    """Where the body never moves, use the reference frame's pixels exactly."""
    a = np.asarray(frame).astype(np.float32)
    r = np.asarray(ref).astype(np.float32)
    w3 = w[..., None]
    pa = np.concatenate([a[..., :3] * a[..., 3:4] / 255, a[..., 3:4]], axis=-1)
    pr = np.concatenate([r[..., :3] * r[..., 3:4] / 255, r[..., 3:4]], axis=-1)
    p = pa * (1 - w3) + pr * w3
    al = np.clip(p[..., 3:4], 0, 255)
    rgb = np.where(al > 0.5, p[..., :3] / np.maximum(al / 255, 1e-4), 0)
    out = np.concatenate([np.clip(rgb, 0, 255), al], axis=-1).astype(np.uint8)
    out[out[..., 3] == 0] = 0
    return Image.fromarray(out, "RGBA")


def between_comp(a: Image.Image, b: Image.Image, ts):
    """In-betweens for a pose that also travels (a jump): the travel between the two frames is taken out
    first (silhouette centres laid on top of each other), only the change of pose is interpolated, and the
    travel is put back in proportion. The interpolator is much better at small changes."""
    def centre(im):
        ys, xs = np.nonzero(np.asarray(im.getchannel("A")) > 128)
        return float(xs.mean()), float(ys.mean())
    (ax, ay), (bx, by) = centre(a), centre(b)
    dx, dy = int(round(bx - ax)), int(round(by - ay))
    pad = max(abs(dx), abs(dy))
    if pad == 0:
        return interp.between(a, b, ts)
    size = (a.width + 2 * pad, a.height + 2 * pad)
    A = Image.new("RGBA", size, (0, 0, 0, 0)); A.paste(a, (pad, pad))
    B = Image.new("RGBA", size, (0, 0, 0, 0)); B.paste(b, (pad - dx, pad - dy))
    out = []
    for t, m in zip(ts, interp.between(A, B, ts)):
        sx, sy = int(round(t * dx)), int(round(t * dy))
        out.append(m.crop((pad - sx, pad - sy, pad - sx + a.width, pad - sy + a.height)))
    return out


def build(keys, plan, static_w=None, log=None):
    tick = int(plan.get("tick", 40))
    steps = plan["steps"]
    loop = bool(plan.get("loop", True))
    frames, durs, src, at = [], [], [], []               # at: for a frame made between two drawings, how far along the way it was planned
    cache = {}
    for i, st in enumerate(steps):
        k = int(st["key"])
        frames.append(keys[k])
        durs.append(max(tick, int(st.get("hold", tick))))
        src.append(k); at.append(None)
        if st.get("sway"):
            sw = st["sway"]; n = max(1, round(int(sw["move"]) / tick) - 1)
            ts = [round(float(sw["reach"]) * float(np.sin(np.pi * (j + 1) / (n + 1))), 3) for j in range(n)]
            ks = int(sw["key"]); ck = (k, ks, tuple(sorted(set(ts))))
            if ck not in cache:
                cache[ck] = dict(zip(ck[2], interp.between(keys[k], keys[ks], ck[2])))
            for t in ts:
                f = cache[ck][t]
                frames.append(pin_static(f, keys[0], static_w) if static_w is not None else f); durs.append(tick); src.append(None); at.append(None)
        last = i == len(steps) - 1
        if last and not loop:
            break
        k2 = int(steps[(i + 1) % len(steps)]["key"])
        move = int(st.get("move", 0))
        n = max(0, round(move / tick) - 1)
        if n == 0 or k2 == k:
            continue
        ts = ease(n, st.get("ease", "inout"))
        gap = [i for i, t in enumerate(ts) if 0.4 < t < 0.6] if st.get("skip_middle") else []
        ts = [t for i, t in enumerate(ts) if i not in gap]
        if not ts:
            durs[-1] += tick * len(gap)
            continue
        left = [j for j, t in enumerate(ts) if any(abs(t - float(q)) < 0.015 for q in st.get("leave", ()))]
        ck = (k, k2, tuple(round(t, 4) for t in ts), tuple(left))
        if ck not in cache:
            def make(times, a=keys[k], b=keys[k2]):
                mids = (between_comp(a, b, times) if plan.get("comp") else interp.between(a, b, times)) if times else []
                return [pin_static(m, keys[0], static_w) for m in mids] if static_w is not None else mids
            made = iter(make([t for j, t in enumerate(ts) if j not in left])); note = {}
            got = smear.drop([None if j in left else next(made) for j in range(len(ts))], tick, keys[k], keys[k2], ts, make, note=note)
            cache[ck] = got + ([round(ts[j], 3) for j in note["kept"]],)
            if log:
                log(f"  {k}->{k2}: {n} in-betweens, {len(ts) - len(left) - len(got[0])} smeared ones left out" + (f", {note['again']} made again nearer to a drawing" if note.get("again") else "")
                    + (f", {len(left)} left out because a review found them doubled" if left else ""))
        kept, kd, before, where = cache[ck]
        durs[-1] += before
        kd = list(kd)
        if gap and kd:                       # the time of the middle ones goes to the two frames around the gap
            j = min(gap[0], len(kd)) - 1
            for g in range(len(gap)):
                if j >= 0 and (g % 2 == 0 or j + 1 >= len(kd)):
                    kd[j] += tick
                elif j + 1 < len(kd):
                    kd[j + 1] += tick
                else:
                    durs[-1] += tick
        frames += kept
        durs += kd
        src += [None] * len(kept); at += where
    return frames, durs, src, at


def preset(name: str, n_keys: int):
    kind, *args = name.split(":")
    if kind == "cycle":
        per, nb = int(args[0]), int(args[1])
        return dict(loop=True, tick=per, steps=[dict(key=k, hold=per, move=per * (nb + 1), ease="linear") for k in range(n_keys)])
    raise ValueError(name)


def main():
    src_dir, out_dir, plan_arg = sys.argv[1:4]
    keys, meta, w = load_keys(src_dir)
    plan = json.load(open(plan_arg)) if os.path.exists(plan_arg) else preset(plan_arg, len(keys))
    frames, durs, src, at = build(keys, plan, w, log=print)
    os.makedirs(out_dir, exist_ok=True)
    for old in os.listdir(out_dir):
        if old.endswith(".png"):
            os.remove(os.path.join(out_dir, old))
    for i, f in enumerate(frames):
        f.save(os.path.join(out_dir, f"{i:03d}.png"))
    meta = dict(meta)
    meta.update(n=len(frames), durations=durs, key_of_frame=src, t_of_frame=at, loop=bool(plan.get("loop", True)), plan=plan)
    json.dump(meta, open(os.path.join(out_dir, "meta.json"), "w"), indent=1)
    print(os.path.basename(out_dir.rstrip("/")), len(keys), "keys ->", len(frames), "frames,", sum(durs), "ms")


if __name__ == "__main__":
    main()
