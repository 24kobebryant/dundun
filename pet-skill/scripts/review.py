#!/usr/bin/env python3
"""The last look at a finished pack, by eyes that did not make it.

  python3 review.py sheets <pack_dir> <review_dir>          every frame of every action: enlarged on numbered sheets, and at the size it
                                                            has on the desktop (real-*.png, light and dark); the legs of a walk, large
                                                            (legs-*.jpg); small pictures in even steps
                                                            of time; a video at normal speed on both backgrounds; form.json to fill in
  python3 review.py record <pack_dir> <review_dir>/form.json     checks the form and writes the result into <pack_dir>/quality.json

Two kinds of faults (references/review.md):
  plain   an owner who is not looking for faults sees it on the desktop; and always: a leg too many, missing or broken, a doubled face,
          the whole pet changing colour.  It stops the pack.
  tiny    only to be found enlarged or frame by frame.  It does not stop the pack; the owner is told.
The reviewer writes "unsure" for what it cannot place.  Then `record` makes <review_dir>/second/ for ANOTHER new agent, who sees real-size
pictures only and decides; record that form in the same way:  review.py record <pack_dir> <review_dir>/second/form.json

Who fills in the form: a NEW agent that did not draw, choose or build anything here.  Give it only the review folder, the two
base images and references/review.md; not your own opinion and not the log.  It writes "reviewer": "independent".
When this agent cannot start another one, look yourself, write "reviewer": "self", and tell the owner in the report that nobody
independent has looked.  The result holds for exactly these files, action by action: after a build that only left actions out,
record the same form again; an action that came out differently needs new sheets and a new review.  `sheets` then shows only those:
what the last review said about an action that the build made exactly as it was stands, and `record` puts the two together.
A plain fault in frames the program made between two drawings needs nothing but another build: build.py reads it here and leaves them out.
Exit code: 0 done / passed, 1 plain faults, 2 the form is not complete, 3 a second look is needed.
"""
import argparse, hashlib, json, os, re, shutil, subprocess, sys
import numpy as np
from PIL import Image, ImageDraw

Image.MAX_IMAGE_PIXELS = None
HERE = os.path.dirname(os.path.abspath(__file__))
ASK = dict(
    parts="exactly four legs, one tail, two ears, two eyes in EVERY frame; nothing doubled, see-through, cut off or left hanging in the air",
    same_animal="face, build, colours and every marking stay the same in EVERY frame and match the base pictures: hold a frame next to them, tail, ears, belly and each leg in turn; no spot changes shape, side or place",
    steady="from one frame to the next nothing flickers, jumps, swells or shrinks: legs and paws keep their width and shade, no tuft of fur comes and goes",
    motion="at normal speed the movement is even and looks like a real animal: no jerk, no stop in the middle, no part that is frozen while the rest moves; the view (front, side) never changes in a single frame",
    edge_on_dark="open the edge_dark sheets and follow the outline all the way round: over the head, between the ears, down the back, under the belly, between the legs, round the tail. No pale or white line, no glow, no haze. Look at the top of the head where the head is lowered",
    edge_on_light="the same on the edge_light sheets: no dark or coloured line, no dirty haze, no holes",
)
ASK_WALK = dict(
    full_stride="near and far legs take turns: half a stride later the OTHER legs are in front, and it is not the same picture again",
    paws="every paw on the ground stays on one line and moves back evenly; every lifted paw swings forward in one go; paws and shanks never turn one way and back",
    body="shoulders, hips and head move a little up and down with the steps",
)

LEGS = ("near front", "far front", "near hind", "far hind")
LEG_ANSWERS = ("whole", "partly hidden", "hidden", "wrong")
ASK_LEGS = ("one answer for every leg in every frame, from the sheets `legs`: follow the leg from the paw up into the body. `whole`: it grows out of the body without a break, bends where the "
            "joints are, ends in a paw, and has the shape, thickness and colour it had in the frame before. `partly hidden` / `hidden`: another leg covers it, and what is to be seen of it is right. "
            "`wrong`: it ends at the top in a round stub or a stick beside the body, has lost its joint, is a lump without a leg, hangs together with the tail or another leg by a strip, or is at once "
            "another leg than in the frame before. Everything `wrong` is also written as a fault under `parts` or `steady`, with these frames. The program cannot see these faults")

# always plain, however short: what it is, and what it is not
ALWAYS = dict(
    legs="more or fewer than four legs; a leg torn, cut short, ending without a paw or not joined to the body (a stub, a stick, a lump). Not: a leg or paw hidden behind another part, or soft but whole",
    face="two heads or faces mixed: an extra eye, nose, mouth or ear, an ear or eye gone. Not: eyes that are shut, an ear turned out of view",
    colour="the whole pet changes its colour or shade. Not: one marking or one leg",
)
MARKS = ("plain", "tiny", "unsure")
IN_FRAME = ("parts", "same_animal", "edge_on_dark", "edge_on_light")      # what is wrong in a frame itself; steady and motion ask how one frame follows the other
EXAMPLE = dict(frames=[3, "9-15"], what="which part, what is wrong with it", always="one of: legs, face, colour; or leave it empty: \"\"", mark="plain, tiny or unsure", why="what is to be seen of it on the real-size sheet")


def digest(pack):
    h = hashlib.sha256()
    for f in sorted(os.listdir(pack)):
        if f == "pet.json" or f.endswith(".png"):
            h.update(f.encode()); h.update(open(os.path.join(pack, f), "rb").read())
    return h.hexdigest()


def each(pack):
    """A fingerprint of every action, what is shown of it and for how long: it stays the same when other actions are left out of the pack."""
    return {r["state"]: hashlib.sha256(json.dumps([r["frames"], r["durations"], r.get("scale"), r.get("anchor"), r.get("play"), r.get("enter"), r.get("exit")]).encode()
                                       + b"".join(f.tobytes() for f in F)).hexdigest() for r, F in rows(pack)}


def other_build(pack, f):
    """Why this form does not say anything about this pack, or nothing."""
    if f.get("pack") == digest(pack):
        return []
    was, now = f.get("prints") or {}, each(pack); new = sorted(st for st in now if was.get(st) != now[st])
    return [f"built again since the review: {', '.join(new)}: make new sheets"] if new else []


def earlier(pack, form=None, now=None):
    """What the last review said about the actions that this build made exactly as they were then: ({action: [its faults]}, that review).
    The build keeps that review in quality.json ("earlier").  An action that is on the form is looked at again and not taken from there."""
    p = os.path.join(pack, "quality.json"); e = (json.load(open(p)).get("earlier") or {}) if os.path.exists(p) else {}; now = now or each(pack)
    same = [st for st in now if (e.get("prints") or {}).get(st) == now[st] and st not in ((form or {}).get("actions") or {})]
    return {st: [x for x in e.get("faults", []) if x["action"] == st] for st in same}, e


def state(pack):
    """(review, text): the passed review of exactly this pack, or None and why there is none."""
    p = os.path.join(pack, "quality.json"); r = json.load(open(p)).get("review") if os.path.exists(p) else None
    if not r:
        return None, "not reviewed yet: scripts/review.py"
    if r["pack"] != digest(pack):
        return None, "the pack has changed since its review: review it again"
    if not r["passed"]:
        return None, "the review found: " + "; ".join(r["found"])
    return r, "passed, reviewer: " + r["reviewer"] + ("" if r["reviewer"] == "independent" else " (nobody independent has looked: tell the owner)") + (
        f"; tell the owner of {len(r['small'])} tiny blemishes: " + "; ".join(r["small"]) if r.get("small") else "")


def rows(pack):
    m = json.load(open(os.path.join(pack, "pet.json"))); open_ = {}
    for r in m["rows"]:
        big = r.get("sheet2x") or (None if r.get("sheet") else m.get("spritesheet2xPath")); f = big or r.get("sheet") or m["spritesheetPath"]
        im = open_.setdefault(f, Image.open(os.path.join(pack, f)).convert("RGBA")) if len(open_) < 2 else Image.open(os.path.join(pack, f)).convert("RGBA")
        k = 2 if big else 1; w, h = [int(v * k) for v in (r.get("cell") or m["cell"])]; c = r.get("columns") or m["columns"]; top = r.get("row", 0)
        yield r, [im.crop((i % c * w, (top + i // c) * h, (i % c + 1) * w, (top + i // c + 1) * h)) for i in range(r["frames"])]


def real_size(r, F, k, out):
    """Every shown frame as large as on the desktop, in order, with its number and its time on the screen."""
    st = r["state"]; z = (r.get("scale") or 1.0) / k; names = []
    bb = [f.getbbox() or (0, 0, 1, 1) for f in F]; box = (min(b[0] for b in bb), min(b[1] for b in bb), max(b[2] for b in bb), max(b[3] for b in bb))
    w, h = max(1, round((box[2] - box[0]) * z)), max(1, round((box[3] - box[1]) * z)); held = []
    for i, f in enumerate(F):                            # a picture that is simply held is shown once, with its whole time
        c = f.crop(box).convert("RGBa").resize((w, h), Image.LANCZOS).convert("RGBA"); raw = c.tobytes()
        if held and raw == held[-1][3]:
            held[-1][1], held[-1][2] = i, held[-1][2] + r["durations"][i]
        else:
            held.append([i, i, r["durations"][i], raw, c])
    cw, ch = max(w, 96) + 6, h + 18; cols = max(1, 1500 // cw); per = cols * max(1, 1300 // ch)
    for bg, back, ink in (("light", (236, 238, 241), (70, 70, 70)), ("dark", (40, 43, 50), (200, 200, 200))):
        for p in range(0, len(held), per):
            part = held[p:p + per]; o = Image.new("RGB", (cols * cw, -(-len(part) // cols) * ch), back); d = ImageDraw.Draw(o)
            for n, (i, j, t, _, c) in enumerate(part):
                x, y = n % cols * cw, n // cols * ch; o.paste(c, (x + (cw - w) // 2, y + 16), c)
                d.text((x + 3, y + 2), (f"{i}" if i == j else f"{i}-{j}") + f"  {t:.0f} ms", fill=ink)
            f = f"real-{st}-{bg}-{p // per + 1}.png"; o.save(os.path.join(out, f)); names.append(f)
    return names


def leg_sheets(st, F, out, cols=3, width=640, per=6):
    """The legs of every frame of a walk, large, in order: from the lower part of the body down to the ground."""
    F = [Image.fromarray(f) if isinstance(f, np.ndarray) else f for f in F]; bb = [f.getbbox() or (0, 0, 1, 1) for f in F]
    x0, y0, x1, y1 = min(b[0] for b in bb), min(b[1] for b in bb), max(b[2] for b in bb), max(b[3] for b in bb); y0 = round(y0 + 0.42 * (y1 - y0)); h = round((y1 - y0) * width / (x1 - x0)); names = []
    for p in range(0, len(F), per):
        part = F[p:p + per]; o = Image.new("RGB", (cols * (width + 8), -(-len(part) // cols) * (h + 30)), (150, 170, 198)); d = ImageDraw.Draw(o)
        for k, f in enumerate(part):
            c = f.crop((x0, y0, x1, y1)).resize((width, h), Image.LANCZOS); x, y = k % cols * (width + 8), k // cols * (h + 30)
            o.paste(c, (x, y + 24), c); d.text((x + 8, y + 6), f"{st}  frame {p + k}", fill=(20, 20, 20))
        names.append(f"legs-{st}-{p // per + 1}.jpg"); o.save(os.path.join(out, names[-1]), quality=92)
    return names


def thumb(f, size=48):
    a = np.asarray(f.getchannel("A")) > 16; ys, xs = np.nonzero(a)
    if not len(xs):
        return np.zeros((size, size, 4), int)
    return np.asarray(f.crop((xs.min(), ys.min(), xs.max() + 1, ys.max() + 1)).convert("RGBa").resize((size, size), Image.BOX)).astype(int)


def of_the_turn(pack, st, F, turn):
    """Every side action begins with the turn to the side and ends with the turn back: the same pictures as in turn-to-side.  Which frames of
    this action they are, {frame: frame of turn-to-side}, without the one next to the action's own frames.  The build says so
    (build-report.json, "turn"); the pictures are held against each other all the same, and where one differs nothing is taken out."""
    p = os.path.join(pack, "build-report.json"); runs = (json.load(open(p))["actions"].get(st) or {}).get("turn") if os.path.exists(p) and turn else None; out = {}
    for a, b, way in runs or ():
        if b - a + 1 != len(turn) or not 0 <= a <= b < len(F):
            continue
        m = {i: (i - a if way > 0 else b - i) for i in range(a, b + 1)}
        if all(np.abs(thumb(F[i]) - turn[j]).mean() < 8 for i, j in m.items()):
            m.pop(b if a == 0 else a); out.update(m)
    return out


def spans(numbers_):
    out = []
    for i in sorted(numbers_):
        if out and out[-1][1] == i - 1:
            out[-1][1] = i
        else:
            out.append([i, i])
    return ", ".join(f"{a}-{b}" if a != b else f"{a}" for a, b in out)


def sheets(pack, out, per=12, cols=3, width=520):
    os.makedirs(out, exist_ok=True); now = each(pack); kept, _ = earlier(pack, now=now)
    if kept and len(kept) == len(now):
        print("every action is as it was at the last review, nothing is to be looked at: record the last form again (references/review.md)"); return
    old = os.path.join(out, "form.json")
    if os.path.exists(old):                              # sheets of an earlier look, at another build: none of them may be taken for this one's
        for v in (json.load(open(old)).get("actions") or {}).values():
            for n in [n for k in ("sheets", "legs", "real_size", "in_time") for n in v.get(k) or []] + [v.get("edge_dark"), v.get("edge_light")]:
                if n and os.path.basename(n) == n and os.path.exists(os.path.join(out, n)):
                    os.remove(os.path.join(out, n))
        shutil.rmtree(os.path.join(out, "second"), ignore_errors=True)
    form = dict(reviewer="", by="", pack=digest(pack), prints=now, how_to_write_a_fault=EXAMPLE, always_plain=ALWAYS, actions={})
    if kept:
        form["not_again"] = dict(actions=sorted(kept), why="built exactly as they were at the last review: what was found then stands. They are not on the sheets and not on this form; in the videos pass over them")
    big2x = json.load(open(os.path.join(pack, "pet.json"))).get("spritesheet2xPath")
    turn = next(([thumb(f) for f in F] for r, F in rows(pack) if r["state"] == "turn-to-side"), None)
    for r, F in rows(pack):
        st = r["state"]
        if st in kept:
            continue
        bb = [f.getbbox() or (0, 0, 1, 1) for f in F]; twice = {} if st.startswith(("turn-", "running-")) else of_the_turn(pack, st, F, turn)
        box = (min(b[0] for b in bb), min(b[1] for b in bb), max(b[2] for b in bb), max(b[3] for b in bb)); s = width / (box[2] - box[0])
        hh = round((box[3] - box[1]) * s)
        if hh > 620:
            s *= 620 / hh; hh = 620
        w = round((box[2] - box[0]) * s); names, shown, last = [], [], None
        for i, f in enumerate(F):                        # a held or only breathing picture is shown once; the videos have every frame
            if i in twice:                               # the pictures of the turn are on its own sheets
                continue
            c = f.crop(box).convert("RGBa"); b = np.asarray(c.resize((max(1, c.width // 8), max(1, c.height // 8)), Image.BOX)).astype(int)
            if last is None or i == len(F) - 1 or (np.abs(b - last).max(-1) > 40).sum() >= 3 or st.startswith("running-"):
                shown.append(i); last = b
        for p in range(0, len(shown), per):
            part = shown[p:p + per]; o = Image.new("RGB", (cols * width, -(-len(part) // cols) * (hh + 28)), (118, 138, 168)); d = ImageDraw.Draw(o)
            for k, i in enumerate(part):
                im = F[i].crop(box).resize((w, hh), Image.LANCZOS); x, y = k % cols * width, k // cols * (hh + 28)
                o.paste(im, (x + (width - w) // 2, y + 26), im); d.text((x + 8, y + 6), f"{st}  frame {i}", fill=(255, 255, 255))
            n = f"{st}-{p // per + 1}.jpg"; o.save(os.path.join(out, n), quality=90); names.append(n)
        pick = [shown[round(k * (len(shown) - 1) / 11)] for k in range(12)] if len(shown) > 12 else shown; rim = {}       # a pale rim does not show on the grey blue of the sheets above
        for bg, back, ink in (("dark", (18, 19, 23), (200, 200, 200)), ("light", (246, 247, 249), (70, 70, 70))):
            o = Image.new("RGB", (cols * width, -(-len(pick) // cols) * (hh + 28)), back); d = ImageDraw.Draw(o)
            for k, i in enumerate(pick):
                im = F[i].crop(box).resize((w, hh), Image.LANCZOS); x, y = k % cols * width, k // cols * (hh + 28)
                o.paste(im, (x + (width - w) // 2, y + 26), im); d.text((x + 8, y + 6), f"{st}  frame {i}", fill=ink)
            rim["edge_" + bg] = f"edge-{bg}-{st}.jpg"; o.save(os.path.join(out, rim["edge_" + bg]), quality=92)
        step = 40 if st.startswith("running-") else 80; du = r["durations"]; at, line = 0, []     # evenly spaced in time, for eyes that cannot play a video
        for i, t in enumerate(du):
            line += [i] * (len(range(-(-at // step), -(-(at + t) // step)))); at += t
        ms = min(150 / w, 150 / hh); mw, mh = max(1, round(w * ms)), max(1, round(hh * ms)); small = {i: F[i].crop(box).resize((mw, mh), Image.LANCZOS) for i in set(line)}; moves = []
        for p in range(0, len(line), 144):
            part = line[p:p + 144]; o = Image.new("RGB", (12 * 156, -(-len(part) // 12) * (mh + 18)), (28, 30, 38)); d = ImageDraw.Draw(o)
            for k, i in enumerate(part):
                x, y = k % 12 * 156, k // 12 * (mh + 18); o.paste(small[i], (x + (156 - mw) // 2, y + 16), small[i]); d.text((x + 4, y + 2), f"{(p + k) * step} ms  f{i}", fill=(200, 200, 200))
            n = f"motion-{st}-{p // 144 + 1}.jpg"; o.save(os.path.join(out, n), quality=90); moves.append(n)
        ask = dict(ASK, **(ASK_WALK if st.startswith("running-") else {}))
        note = "every frame" if len(shown) == len(F) else f"{len(shown)} of {len(F)} frames: a picture that is held or only breathes is shown once; the videos have every frame"
        if twice:
            note += (f". Frames {spans(twice)} are the turn to the side{' and the turn back' if len(twice) > len(set(twice.values())) else ''}, the same pictures as turn-to-side {spans(set(twice.values()))}: they are not shown again here. "
                     + ("Look at them on the sheets of turn-to-side; what is wrong in them is written there, once, with \"also_in\""
                        if "turn-to-side" not in kept else "They were looked at in the last review and have not changed")
                     + ". The real_size and in_time sheets of this action have every frame: how the turn joins the rest is judged there")
        legs = {}
        if st.startswith("running-"):
            legs = dict(legs=leg_sheets(st, F, out), leg_by_leg=dict(ask=ASK_LEGS, answers=[dict(frame=i, **{k: "" for k in LEGS}) for i in range(len(F))]))
        form["actions"][st] = dict(sheets=names, **legs, real_size=real_size(r, F, 2 if r.get("sheet2x") or not r.get("sheet") and big2x else 1, out), **rim, in_time=moves, frames=len(F), on_the_sheets=note, seen="",
                                   **{k: dict(ask=t, answer="", faults=[]) for k, t in ask.items()})
    chk = os.path.join(HERE, "check_pack.py"); look, must, refused = [], [], []
    for bg in ("light", "dark"):
        t = subprocess.run([sys.executable, "-B", chk, pack, "--preview", os.path.join(out, f"normal-speed-{bg}.mp4"), "--bg", bg, "--height", "260"],
                           capture_output=True, text=True).stdout
        try:
            rep = json.JSONDecoder().raw_decode(t[t.index("{"):])[0]; look, must = rep["faults"] + rep["warnings"], rep["must_look"]; refused = rep["faults"]
        except ValueError:
            pass
    form["must_look"] = [dict(x, answer="", why="") for x in must if x["action"] not in kept]
    form["look_closely_at"] = [w for w in look if "reserved state" not in w and not (w.startswith("no ") and w.endswith(" row")) and not w.startswith("no walk")    # an absent action is not the reviewer's matter
                               and w.split(":")[0].split(",")[0].strip() not in kept]
    json.dump(form, open(os.path.join(out, "form.json"), "w"), ensure_ascii=False, indent=1)
    n = sum(len(v["sheets"]) for v in form["actions"].values())
    print(f"{n} sheets of {len(form['actions'])} actions, two videos and form.json in {out}. Next: references/review.md")
    if refused:
        print("BUT this pack is not ready for a review: check_pack.py finds faults in it, and no review takes them away. Mend them or leave that action out "
              "(SKILL.md, step 7), build, and make the sheets again:\n- " + "\n- ".join(refused))


def numbers(frames):
    out = []
    for x in frames if isinstance(frames, list) else [frames]:
        a, _, b = str(x).strip().partition("-")
        if a.isdigit() and (not b or b.isdigit()):
            out += range(int(a), int(b or a) + 1)
    return sorted(set(out))


def told(f):
    return f"{f['action']}: {f['what']} (frames {', '.join(map(str, f['frames'])) if isinstance(f['frames'], list) else f['frames']})"


def made_of(pack, action, frames, exact=False):
    """Which drawings the frames of a fault are, or lie between: ["waveA8 3-4"].  From build-report.json; nothing when that is not there.
    exact: as the build names them, one by one: "waveA8 4-3@0.25" is the frame a quarter of the way from drawing 4 to drawing 3."""
    p = os.path.join(pack, "build-report.json"); d = (json.load(open(p))["actions"].get(action) or {}).get("drawings") if os.path.exists(p) else None; got = []
    for x in frames if d and isinstance(frames, list) else ():
        v = [int(q) for q in re.findall(r"\d+", str(x))][:2]
        for w, a, b in d:
            m = re.fullmatch(r"(\S+) (\d+)-(\d+)(@[\d.]+)?", w)       # there and back are the same pair of drawings; "8-8" is one drawing that breathes
            if m and not exact:
                lo, hi = sorted((int(m[2]), int(m[3]))); w = f"{m[1]} {lo}-{hi}" if lo != hi else f"{m[1]} {lo}"
            got += [w] if v and a <= v[-1] and b >= v[0] and w not in got else []
    return got


def of_the_frame(x):
    """Is it a fault of single pictures (a part doubled or missing; one picture that is thinner, paler than those before and after it) and not of
    the way from one picture to the next?  The question says so; under `steady` the frames do: single numbers are pictures, "31-32" is a step."""
    return x.get("question") in IN_FRAME or x.get("question") == "steady" and isinstance(x["frames"], list) and all(re.fullmatch(r"\d+", str(v).strip()) for v in x["frames"])


def left_out(pack, x):
    """Where a plain fault lies in frames the program made between two drawings and in nothing else, and is a fault of these frames themselves
    (a second nose, a paw that fades): [("turn8", "2-3@0.5")], or ("turn8", "2-3") when the build did not say which frame is which.
    The next build leaves exactly these frames out by itself (build.py); nobody edits anything.  Not for a jerk or a jump: fewer frames do not mend that."""
    if not of_the_frame(x) or x["action"].startswith("running-"):
        return []
    w = made_of(pack, x["action"], x["frames"]); one = made_of(pack, x["action"], x["frames"], exact=True)
    if not w or not all(re.fullmatch(r"\S+ \d+-\d+", v) for v in w):
        return []
    return [tuple(v.split()) for v in (one if all("@" in v for v in one) else w)]


def mend(pack, plain):
    """For every plain fault the cheapest thing that may mend it."""
    out = []
    for x in plain:
        if x["action"].startswith("running-"):
            out.append("the walk: no grid is drawn again for it. references/walk.md, \"You see something the program does not name\": let another drawing take the place of the bad one "
                       "(not_fore, not_hind, set_fore, set_hind in walk/choices.json; which drawing a frame shows is in walk/report.json), or ask for one more grid of that leg (walk_step.py <work> --more \"far front\"); run walk_step.py until it prints \"done\", then build")
            continue
        w = made_of(pack, x["action"], x["frames"]); mid = [q for q in w if re.fullmatch(r"\S+ \d+-\d+", q)]; own = [q for q in w if re.fullmatch(r"\S+ \d+", q)]
        step = not of_the_frame(x) and (mid or len(own) > 1)                    # not a bad frame: the way from one frame to the next
        one = [v for v in made_of(pack, x["action"], x["frames"], exact=True) if "@" in v]
        if left_out(pack, x):
            out.append(f"{x['action']}: it is in frames the program made between two drawings ({', '.join(mid)}). Nothing to edit: build again, the program leaves these frames out from now on (it writes them into pet.json \"cuts\" itself)")
        elif step:
            out.append(f"{x['action']}: the step from one drawing to the next is too big for the frames the program can make between them ({', '.join(mid or own)}); fewer frames do not mend that. "
                       "redraw.py that grid with --fix sequence, and say in --feedback which pose is missing between the two"
                       + (". Only if one of these frames is wrong in itself, a part missing, melted or doubled in that one picture (look at it; the second look may say so): leave that one frame out instead, "
                          "work/pet.json " + "; ".join('"cuts": {"%s": ["%s"]}' % tuple(v.split()) for v in one) + ", and build" if one else ""))
        elif own:
            out.append(f"{x['action']}: the drawing itself ({', '.join(own)}). One or two drawings that can be done without: pet.json " + "; ".join('"skip": {"%s": [%s]}' % tuple(q.split()) for q in own) + ", no image; otherwise redraw.py that grid")
        if w and not mid and not own:
            out.append(f"{x['action']}: on the way from quiet sitting or between two pieces ({', '.join(w)}): the first drawing does not fit the sitting pose, redraw.py that grid")
    return list(dict.fromkeys(out))


PARTS = dict(fore=("front", "fore"), hind=("hind", "rear", "back leg", "back paw"), tail=("tail",), head=("face", "head", "muzzle", "eye", "ear", "nose", "mouth", "cheek", "whisker", "chin"),
             body=("belly", "flank", "chest", "body", "coat", "rump", "shoulder", "neck"))


def frame_prints(pack):
    return {r["state"]: [hashlib.sha256(f.tobytes()).hexdigest()[:16] for f in F] for r, F in rows(pack)}


def same_place(a, b):
    """Do two faults, in the words of two reviewers, speak of the same part of the pet."""
    part = lambda t: {k for k, w in PARTS.items() if any(v in t.lower() for v in w)}
    side = lambda t: {k for k in ("near", "far") if re.search(r"\b%s\b" % k, t.lower())}
    pa, pb, sa, sb = part(a), part(b), side(a), side(b)
    return bool(pa & pb) and (not sa or not sb or bool(sa & sb))


def settled(pack, e, plain, small):
    """What one review has called tiny, another does not call plain as long as the frames are the very same pictures: else a pet is handed over
    or not by who happens to look.  Only that place: the same action, frames that were all among those of the tiny fault and have not changed
    by a pixel, the same part of the pet.  What this review says is written down with the fault ("raised") and shown, but does not stop the pack.
    Everything that is new, or on frames that were made again, is judged as always."""
    was, tiny = e.get("frame_prints") or {}, [y for y in e.get("faults", []) if y.get("mark") == "tiny"]
    if not was or not tiny:
        return plain, small
    now = frame_prints(pack); stay = []
    for x in plain:
        n = numbers(x["frames"]); have = now.get(x["action"], []); mine = {have[i] for i in n if i < len(have)}
        old = next((y for y in tiny if y["action"] == x["action"] and n and len(mine) == len(set(n)) and same_place(x["what"], y["what"])
                    and mine <= {was.get(y["action"], [])[i] for i in numbers(y["frames"]) if i < len(was.get(y["action"], []))}), None)
        if old:
            small = small + [dict(x, raised=dict(by="this review calls it plain", why=x.get("second_look") or x.get("why", ""), was=old["what"]))]
        else:
            stay.append(x)
    return stay, small


def keep(pack, f, plain, small, second=None):
    p = os.path.join(pack, "quality.json"); q = json.load(open(p)) if os.path.exists(p) else {}
    plain, small = settled(pack, q.get("earlier") or {}, plain, small); up = [x for x in small if x.get("raised")]
    if up:
        print("called plain now, but tiny by the review before, and these frames are the same pictures as then: they stay tiny and do not stop the pack. "
              "Written down in quality.json (review, \"raised\"), tell the owner of them first:\n- " + "\n- ".join(told(x) + ": " + x["raised"]["why"] for x in up))
    q["review"] = dict(passed=not plain, frame_prints=frame_prints(pack), raised=[told(x) for x in up], reviewer=f["reviewer"], by=f.get("by", ""), second=second, pack=digest(pack), found=[told(x) for x in plain], small=[told(x) for x in small],
                       faults=[dict(x, mark=m) for m, l in (("plain", plain), ("tiny", small)) for x in l], prints=each(pack), not_again=f.get("not_again", []))
    json.dump(q, open(p, "w"), ensure_ascii=False)
    if small:
        print("tiny, they do not stop the pack, tell the owner:\n- " + "\n- ".join(told(x) for x in small))
    print("passed" if not plain else "plain faults, the pack is not handed over:\n- " + "\n- ".join(told(x) + ("; the second look: " + x["second_look"] if x.get("second_look") else "") for x in plain))
    if plain:
        for t in mend(pack, plain):
            print("  how to mend " + t)
        print("mend them now: build again where that is all it takes, draw again as long as there are images; what cannot be mended is left out (build.py --leave-out ACTION=\"why\", with --no-images when no image can be made: "
              "in the same build, and named again in every later build), only these actions; then new sheets and a new review of what came out differently, or, when nothing did, this form recorded again (references/review.md): " + ", ".join(sorted({"turn" if x["action"].startswith("turn-") else "walk" if x["action"].startswith("running-") else x["action"] for x in plain})))
    return 1 if plain else 0


def one_each(faults):
    """The unsure ones, the same fault in several actions (also_in) asked once."""
    seen, out = set(), []
    for x in faults:
        if x["mark"] == "unsure" and (x["what"], x["always"]) not in seen:
            seen.add((x["what"], x["always"])); out.append(x)
    return out


def second_form(pack, path, f, faults):
    """The folder for the second look: real-size pictures of the actions in question, and enlarged ones only for what counts however small it is."""
    src = os.path.dirname(os.path.abspath(path)); out = os.path.join(src, "second"); shutil.rmtree(out, ignore_errors=True); os.makedirs(out)
    ask = one_each(faults); acts = sorted({x["action"] for x in ask}); frames = {r["state"]: F for r, F in rows(pack) if r["state"] in acts}
    for st in acts:
        for n in f["actions"][st]["real_size"]:
            shutil.copyfile(os.path.join(src, n), os.path.join(out, n))
    items = []
    for n, x in enumerate(ask, 1):
        it = dict(id=n, action=x["action"], frames=x["frames"], what=x["what"], always=x["always"], answer="", why="")
        if x["always"] in ("legs", "face"):
            F = frames[x["action"]]; no = numbers(x["frames"]) or [0]; no = sorted({min(len(F) - 1, max(0, i + d)) for i in no[:4] for d in (-1, 0, 1)})[:12]
            bb = [F[i].getbbox() or (0, 0, 1, 1) for i in no]; box = (min(b[0] for b in bb), min(b[1] for b in bb), max(b[2] for b in bb), max(b[3] for b in bb))
            w = 640; h = round((box[3] - box[1]) * w / (box[2] - box[0])); o = Image.new("RGB", (3 * w, -(-len(no) // 3) * (h + 24)), (118, 138, 168)); d = ImageDraw.Draw(o)
            for k, i in enumerate(no):
                c = F[i].crop(box).resize((w, h), Image.LANCZOS); y = k // 3 * (h + 24); o.paste(c, (k % 3 * w, y + 22), c); d.text((k % 3 * w + 6, y + 4), f"frame {i}", fill=(255, 255, 255))
            it["enlarged"] = f"item-{n}.jpg"; o.save(os.path.join(out, it["enlarged"]), quality=90)
        items.append(it)
    json.dump(dict(reviewer="", by="", pack=digest(pack), prints=f.get("prints"), first=os.path.basename(path), items_are_in="items.json: open it only after `noticed` is written",
                   noticed={st: dict(sheets=f["actions"][st]["real_size"], faults=[]) for st in acts}), open(os.path.join(out, "form.json"), "w"), ensure_ascii=False, indent=1)
    json.dump(dict(items=items), open(os.path.join(out, "items.json"), "w"), ensure_ascii=False, indent=1)
    json.dump(dict(faults=faults, reviewer=f["reviewer"], by=f.get("by", ""), not_again=f.get("not_again", [])), open(os.path.join(src, "first-look.json"), "w"), ensure_ascii=False, indent=1)
    print(f"{len(ask)} faults are marked unsure. A second new agent decides, from the real-size pictures: {out}, references/review.md, \"For the second look\". "
          f"Then: review.py record {pack} {os.path.join(out, 'form.json')}")
    return 3


def record_second(pack, path, f):
    here = os.path.dirname(os.path.abspath(path)); one = json.load(open(os.path.join(here, "..", "first-look.json"))); items = json.load(open(os.path.join(here, "items.json")))["items"]; bad = []
    if f.get("reviewer") not in ("independent", "self"):
        bad.append('"reviewer" must be "independent" or "self"')
    bad += other_build(pack, f); asked = one_each(one["faults"]); here_now = {r["state"] for r, _ in rows(pack)}
    if len(items) != len(asked):
        bad.append("items.json has lost or gained entries")
    for it in items:
        if it.get("answer") not in ("plain", "tiny", "not there") or not it.get("why"):
            bad.append(f"item {it.get('id')}: answer \"plain\", \"tiny\" or \"not there\", and say why")
    if bad:
        print("not recorded:\n- " + "\n- ".join(bad)); return 2
    ans = {(x["what"], x["always"]): it["answer"] for x, it in zip(asked, items)}; said = {(x["what"], x["always"]): it["why"] for x, it in zip(asked, items)}
    mark = [x["mark"] if x["mark"] != "unsure" else ans[(x["what"], x["always"])] for x in one["faults"]]
    seen = [dict(x, second_look=said[(x["what"], x["always"])]) if x["mark"] == "unsure" else x for x in one["faults"]]
    plain, small = ([x for x, m in zip(seen, mark) if m == w and x["action"] in here_now] for w in ("plain", "tiny"))
    both = "independent" if one["reviewer"] == f["reviewer"] == "independent" else "self"
    return keep(pack, dict(reviewer=both, by=one["by"], not_again=one.get("not_again", [])), plain, small, second=f.get("by", ""))


def leg_by_leg(st, v, n):
    """What is missing in the answers for each leg in each frame of a walk."""
    rows_ = {r.get("frame"): r for r in (v.get("leg_by_leg") or {}).get("answers", [])}; bad = []
    open_ = [i for i in range(n) if any(rows_.get(i, {}).get(k) not in LEG_ANSWERS for k in LEGS)]
    if open_:
        bad.append(f"{st}, leg_by_leg: every leg in every frame needs an answer ({', '.join(LEG_ANSWERS)}); missing in frames {', '.join(map(str, open_))}")
    listed = set()
    for k in list(ASK) + list(ASK_WALK):
        for x in v.get(k, {}).get("faults", []):
            fr = x.get("frames"); listed |= set(range(n)) if "all" in (fr if isinstance(fr, list) else [fr]) else set(numbers(fr))
    lost = [i for i in range(n) if any(rows_.get(i, {}).get(k) == "wrong" for k in LEGS) and i not in listed]
    if lost:
        bad.append(f"{st}, leg_by_leg: a leg is `wrong` in frames {', '.join(map(str, lost))}, but no fault names these frames: write it under parts or steady")
    return bad


def record(pack, path):
    f = json.load(open(path)); bad = []
    if "noticed" in f:
        return record_second(pack, path, f)
    if f.get("reviewer") not in ("independent", "self"):
        bad.append('"reviewer" must be "independent" or "self"')
    bad += other_build(pack, f); frames = {r["state"]: r["frames"] for r, _ in rows(pack)}; kept, was = earlier(pack, f)
    want = set(frames) - set(kept); faults = [x for st in sorted(kept) for x in kept[st]]          # not built again since the last review: what was found then stands
    f = dict(f, not_again=sorted(kept))
    if kept:
        f = dict(f, reviewer=f.get("reviewer") if was.get("reviewer") == "independent" else "self" if f.get("reviewer") in ("independent", "self") else f.get("reviewer"),
                 by=f"{f.get('by', '')}; the actions not built again: {was.get('by', '').split('; the actions not built again')[0]}")
    for st in sorted(want):
        v = f["actions"].get(st)
        if not v:
            bad.append(f"{st}: not on the form"); continue
        if len(v.get("seen", "").split()) < 4 and len(v.get("seen", "")) < 12:
            bad.append(f'{st}: "seen" is empty: say in one sentence what the pet does on the sheets')
        for k in list(ASK) + (list(ASK_WALK) if st.startswith("running-") else []):
            q = v.get(k, {}); l = q.get("faults", [])
            if q.get("answer") not in ("clean", "faults") or (q["answer"] == "faults") != bool(l):
                bad.append(f'{st}, {k}: the answer must be "clean" (no faults listed) or "faults" (at least one listed)')
            for x in l:
                al = (x.get("always") or "").strip(); al = "" if al.lower() in ("empty", "none", "no", "-") else al
                if not x.get("what") or not x.get("frames") or x.get("mark") not in MARKS or al not in ("",) + tuple(ALWAYS):
                    bad.append(f"{st}, {k}: every fault needs frames, what, mark ({', '.join(MARKS)}) and always ({', '.join(ALWAYS)}, or an empty text \"\")"); continue
                if al and x["mark"] == "tiny":
                    bad.append(f'{st}, {k}: "{x["what"][:60]}" is of the kind that is always plain ({al}): write plain, or unsure if you doubt that it is there, or leave "always" empty if it is something else'); continue
                for a in [st] + [o for o in x.get("also_in", []) if o in want]:
                    faults.append(dict(action=a, question=k, frames=x["frames"] if a == st else ["the same place"], what=x["what"], always=al, mark=x["mark"], why=x.get("why", "")))
        if st.startswith("running-"):
            bad += leg_by_leg(st, v, frames[st])
    for n, x in enumerate(f.get("must_look", []), 1):    # a little over a limit of the program: this answer decides
        if x["action"] not in want:
            continue
        if x.get("answer") not in MARKS + ("not there",) or not x.get("why"):
            bad.append(f'must_look, entry {n} ({x["action"]}, frames {x["frames"]}): answer {", ".join(MARKS)} or not there, from the real-size sheet, and say why'); continue
        if x["answer"] != "not there":
            faults.append(dict(action=x["action"], question="must_look", frames=x["frames"], what=x["what"], always="", mark=x["answer"], why=x["why"]))
    if bad:
        print("not recorded:\n- " + "\n- ".join(bad)); return 2
    if any(x["mark"] == "unsure" for x in faults):
        p = os.path.join(pack, "quality.json"); q = json.load(open(p)) if os.path.exists(p) else {}
        if q.pop("review", None):
            json.dump(q, open(p, "w"), ensure_ascii=False)
        return second_form(pack, path, f, faults)
    return keep(pack, f, [x for x in faults if x["mark"] == "plain"], [x for x in faults if x["mark"] == "tiny"])


if __name__ == "__main__":
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("do", choices=["sheets", "record"]); ap.add_argument("pack"); ap.add_argument("path"); a = ap.parse_args()
    sys.exit(sheets(a.pack, a.path) or 0 if a.do == "sheets" else record(a.pack, a.path))
