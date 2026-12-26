"""Assemble the walk cycle from a bank of drawn poses (see gait.py).

    python walk_build.py <bank dir> <paws.json> <out dir> [canon=A6] [prefer=A] [n=24] [k=1.0]
                         [min_gap=0.035] [max_rms=16] [letters=KABCDG] [tail=x,y;x,y;...] [rig=1] [tail_drop=0] [tail_zone=16]
                         [head_back=2.3] [nod=0.9]             (walk_rig: head steadiness and nodding)
                         [fore=A,B,C,D,G] [hind=A,B1,B2,...]   (letters or frame names allowed for each pair)
                         [prefer_fore=A] [prefer_hind=HJ]      (sheets to favour, per pair; default: prefer)
                         [forekeys=D4,G5,...] [hindkeys=J7,C1,...]   (exact drawings to use, instead of choosing)

<bank dir>  : frames registered by rows.py (several sheets in one run: "walk8 a.png+b.png+... lock=0")
<paws.json> : {"A0": {"fore": [[x, y] or [x, y, "p"], ...], "hind": [...], "near": {"fore": "air", "hind": "ground"}}, ...}
              for every frame.  near: which paw of the pair is the near leg's: "front" / "back" / "air" / "ground"
              (see gait.near_index); it decides in which half of the stride the drawing is used.
letters     : one letter per sheet, in the order of the rows.py run; frame names are letter + index
canon       : the frame whose upper body, head and tail are shown in every output frame
tail        : centre line of the canon's tail, base to tip, in bank canvas pixels
tail_drop   : hang the canon's tail this many pixels lower (tip; tapering to 0 at the base), so that it covers the
              tails of the other drawings, which differ a little
"""
import json
import os
import sys
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), ".."))  # interp.py
import gait
import walk_rig

TAIL_A = "113,94;106,117;92,145;69,170;46,190;21,206"      # tail of frame A6 (walkA8-grid-1) where anchor_x = 272, ground = 267
TAIL_A_AT = (272, 267)


def main():
    bank_dir, paws_path, out_dir = sys.argv[1:4]
    kv = dict(a.split("=", 1) for a in sys.argv[4:])
    frames, m = gait.load_proc(bank_dir)
    letters = kv.get("letters", "KABCDG")
    per = len(frames) // len(letters)
    names = [f"{s}{i}" for s in letters for i in range(per)]
    geom = gait.Geom(anchor_x=m["anchor_x"], ground=m["ground_y"], size=tuple(m["canvas"]))
    if "tail" in kv:                                         # given in this bank's own canvas pixels
        geom.tail = [tuple(float(v) for v in p.split(",")) for p in kv["tail"].split(";")]
    else:
        ox, oy = m["anchor_x"] - TAIL_A_AT[0], m["ground_y"] - TAIL_A_AT[1]
        geom.tail = [(float(p.split(",")[0]) + ox, float(p.split(",")[1]) + oy) for p in TAIL_A.split(";")]
    drop = float(kv.get("tail_drop", 0))
    if drop:                                                 # hang the canonical tail lower than every other one
        ci = names.index(kv.get("canon", "A6"))
        frames[ci], geom.tail = gait.drop_tail(frames[ci], geom.tail, drop, x_full=70 + geom.dx, x_zero=112 + geom.dx)
    bank = gait.Bank(frames, geom, overrides=json.load(open(paws_path)), names=names)
    model = geom.model()
    def skip_for(which):
        allow = [s for s in kv.get(which, "").split(",") if s]
        if not allow:
            return []
        return [i for i, nm in enumerate(names) if not (nm in allow or nm[0] in allow)]
    skip = dict(fore=skip_for("fore"), hind=skip_for("hind"))
    for which in ("fore", "hind"):
        for e in bank.entries(model, which, skip=skip[which]):
            print("  %s %s %s phi=%.3f rms=%4.1f lead(%3.0f,%2.0f) trail(%3.0f,%2.0f)" % (
                which, e["name"], e["side"], e["phi"], e["rms"], e["lead"]["x"], e["lead"]["lift"], e["trail"]["x"], e["trail"]["lift"]))
    rig = None
    if kv.get("rig", "1") != "0":
        rig = walk_rig.make(size=tuple(m["canvas"]), ground=m["ground_y"], k=float(kv.get("k", 1.0)),
                            dx=geom.dx, dy=geom.dy, tail=geom.tail,
                            head_back=float(kv.get("head_back", 2.3)), nod=float(kv.get("nod", 0.9)))
    t0 = time.time()
    keys = {}
    for which in ("fore", "hind"):
        ents = bank.entries(model, which, skip=skip[which])
        if kv.get(which + "keys"):
            want = kv[which + "keys"].split(",")
            byname = {e["name"]: e for e in bank.entries(model, which)}
            keys[which] = sorted([byname[n] for n in want], key=lambda e: e["phi"])
        else:
            keys[which] = gait.choose_keys(ents, min_gap=float(kv.get("min_gap", 0.035)),
                                           prefer=kv.get("prefer_" + which, kv.get("prefer", "A")),
                                           max_rms=float(kv.get("max_rms", 16.0)))
    out, info = gait.build(bank, model, n_frames=int(kv.get("n", 24)), canon_index=names.index(kv.get("canon", "A6")),
                           rig=rig, keys=keys, skip=skip, tail_zone=float(kv.get("tail_zone", 16.0)))
    print("built in %.1fs" % (time.time() - t0))
    for w in ("fore", "hind"):
        print(w, "used:", info["used"][w])
    misses = gait.contact_report(out, model, m["ground_y"])
    print("standing paws off the ground line:", misses if misses else "none")
    meta = dict(state="walk", canvas=m["canvas"], anchor_x=m["anchor_x"], ground_y=m["ground_y"],
                model=dict(L=model.L, beta=model.beta, land=model.land, lift=model.h), keys=info["keys"],
                stride_px=model.L)
    gait.save(out, out_dir, meta, tick=int(kv.get("tick", 40)))


if __name__ == "__main__":
    main()
