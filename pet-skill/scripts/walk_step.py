#!/usr/bin/env python3
"""The walk, one step at a time.  Run it again after doing what it says, until it prints "done".

  python3 walk_step.py <work_dir> [--facing left|right] [--max-extra 4] [--minutes 90] [--tries 24] [--jobs 1] [--slice 8]
  python3 walk_step.py <work_dir> --more "near hind"               one more grid of that leg passing the standing one
  python3 walk_step.py <work_dir> --without E                      go on without a grid that failed its check after its redraws
  python3 walk_step.py <work_dir> --no-more                        no image is left: finish with the drawings that are there
(--redraw E --fix background is what redraw.py calls.)

It keeps its state in <work_dir>/walk/ (or walk-<facing>/ for the direction that is not pet.json's side_facing)
and each run does the next thing that can be done without you:
  1. writes the prompts of the eight walk grids: four quarters of the stride, and each leg passing the standing one.
     The same for every pet: a walk whose near and far legs share their drawings is the same half stride played twice;
  2. when the grids are in <work_dir>/grids/, cuts them into a pose bank and draws the paw review sheets;
  3. when you have checked the paws (walk/paws.json), builds the cycle and judges it with check_walk.py;
  4. when single drawings do not fit, tries other drawings in their place (walk_tune.py: one to two minutes per try, no
     image needed) and keeps what is better.  This takes half an hour or more, so it is done in slices: within 8 minutes or so
     it prints "again" and ends; the next run goes on where this one stopped, also when it was killed in the middle;
  5. holds the result against the best walk so far (walk/best/): a worse one is thrown away, with the grid that made it worse;
  6. when part of the stride has no usable drawing, or a fault stays, writes the prompt for exactly that part and asks for one
     more grid.  Extra grids and grids drawn again share one allowance (--max-extra), and there is a limit of time (--minutes).
     When either is used up it stops with the best walk it has.
A walk that is only a little over a limit in a few frames passes with "must_look": the reviewer decides about these frames.
Exit code: 0 the walk passed the check, 2 not finished: do what it says (generate / check paws / run it again), 1 finished and NOT passed: it must not be packed.
"""
import argparse, datetime, hashlib, json, os, re, shutil, subprocess, sys, time

BEGAN = time.time()
HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE); sys.path.insert(0, os.path.join(HERE, "lib", "walk"))
from PIL import Image  # noqa: E402
import job, make_prompt, review, walk_prompt, walk_tune, which_leg  # noqa: E402

ap = argparse.ArgumentParser()
ap.add_argument("work"); ap.add_argument("--facing", choices=["left", "right"]); ap.add_argument("--max-extra", type=int, default=4)
ap.add_argument("--tries", type=int, default=24); ap.add_argument("--jobs", type=int, default=1, help="builds at the same time; each needs one processor core")
ap.add_argument("--more", metavar="LEG", choices=sorted(walk_prompt.LAND), help="ask for one more grid of this leg passing the standing one")
ap.add_argument("--slice", type=float, default=8.0, help="minutes a call may take while it tries out drawings, so that it ends before the usual limit of ten; 0 = all in one go")
ap.add_argument("--minutes", type=float, default=90.0, help="working time after which no further grid is asked for")
ap.add_argument("--without", metavar="LETTER", help="leave this walk grid out: it is still bad after its redraws")
ap.add_argument("--no-more", action="store_true", help="no more images for the walk: finish with what is there")
ap.add_argument("--redraw", metavar="LETTER", help="add corrections to the prompt of one walk grid that failed its check, e.g. --redraw E --fix background clipped")
ap.add_argument("--feedback", default=""); ap.add_argument("--fix", nargs="+", default=[], choices=sorted(make_prompt.FIX))
a = ap.parse_args()
pet = json.load(open(os.path.join(a.work, "pet.json")))
main_f = pet.get("side_facing", "left")
facing = a.facing or main_f
other = facing != main_f
suffix = f"-{facing}" if other else ""
W = os.path.join(a.work, "walk" + suffix)
G = os.path.join(a.work, "grids")
os.makedirs(W, exist_ok=True); os.makedirs(G, exist_ok=True)
side = os.path.join(a.work, f"base-side{suffix}.png")
pet_f = dict(pet, side_facing=facing)
sp = os.path.join(W, "state.json")
state = json.load(open(sp)) if os.path.exists(sp) else dict(letters=[], extra=0, fills={})
BEST = os.path.join(W, "best")
gpath = lambda L: os.path.join(G, f"walk{L}{suffix}.png")


def keep_state():
    json.dump(state, open(sp, "w"))


def clock():
    """Working time on this walk, in minutes; a longer pause (the computer was off) counts as half an hour at most."""
    t = time.time(); state["minutes"] = state.get("minutes", 0.0) + min(30.0, (t - state.get("seen_at", t)) / 60); state["seen_at"] = t
    keep_state(); return state["minutes"]


def redrawn_so_far():
    """Walk grids of this direction that redraw.py has put away since the last new base.  Not those drawn again only for their background or
    edge (redraw.py, PICTURE_ONLY): they bring no new pose."""
    p = os.path.join(a.work, "archive", "log.json"); log = json.load(open(p, encoding="utf-8")) if os.path.exists(p) else []
    since = max((k + 1 for k, e in enumerate(log) if e["asked"] and e["image"].startswith("base-")), default=0)
    return sum(1 for e in log[since:] if e["asked"] and re.fullmatch("walk[A-Z]" + suffix, e["image"]) and not (e.get("fix") and set(e["fix"]) <= {"background", "halo", "clipped"}))


def spare():
    """How many more images the walk may take: what is left of its allowance, and of the images of an app job (three stay for the key actions)."""
    n = a.max_extra - state["extra"] - redrawn_so_far()
    if os.path.exists("request.json") and os.path.exists("status.json"):
        im = json.load(open("status.json", encoding="utf-8")).get("images") or {}
        n = min(n, im.get("max", 99) - im.get("used", 0) - 3)
    return 0 if state.get("closed") else max(0, n)


def say(code, **kw):
    state["ended"] = bool(kw.get("done")); keep_state()  # build.py --no-walk asks for it: a walk is not left out half way
    if state.get("seen_at"):
        clock()
    print(json.dumps(kw, ensure_ascii=False, indent=1)); sys.exit(code)


if not os.path.exists(side):
    if not other:
        say(2, need="base-side.png", do="make the side base first (SKILL.md step 2)")
    pp = os.path.join(W, "prompt_base-side.txt")
    open(pp, "w").write(make_prompt.build_base(pet_f, "base-side") +
                        f"\n\nThis is the OTHER flank of the animal than in the side view made before: draw the markings of this "
                        f"flank as the photos show them; where no photo shows this flank, keep it plain and consistent with the "
                        f"rest of the coat. Do not simply mirror the other side view.")
    say(2, need=side, prompt=pp, attach=["base-front.png", "the user's photos"],
        do="generate it, check it like any base (facing, four legs, one tail), save it there, run this again")

layout = os.path.join(a.work, "layout-4x2.png")
if not os.path.exists(layout):
    subprocess.run([sys.executable, "-B", os.path.join(HERE, "make_layout.py"), "4", "2", layout], check=True, capture_output=True)


def write_prompt(letter, act, plan):
    json.dump(plan, open(os.path.join(W, f"plan_{letter}.json"), "w"))
    pp = os.path.join(W, f"prompt_walk{letter}.txt")
    open(pp, "w").write(make_prompt.build_side(pet_f, act))
    return pp


def attach(L):
    g = os.path.join(W, f"guide_{L}.png")
    return [os.path.basename(side), "base-front.png", os.path.basename(layout)] + ([os.path.relpath(g, a.work)] if os.path.exists(g) else [])


if a.redraw:
    pp = os.path.join(W, f"prompt_walk{a.redraw}.txt")
    if not os.path.exists(pp):
        say(2, error=f"there is no walk grid {a.redraw} yet")
    text = open(pp).read().split("\n\nCorrections from the previous attempt")[0].split("\n\nWhat was wrong in the previous attempt")[0]
    open(pp, "w").write("\n\n".join([text] + ([make_prompt.fixes_block(a.fix, pet.get("species", "cat"))] if a.fix else []) + ([make_prompt.wrong_before(a.feedback)] if a.feedback else [])))
    say(2, prompt=pp, attach=attach(a.redraw), do=f"generate walk{a.redraw} again from this prompt, replace {os.path.join(G, 'walk' + a.redraw + suffix + '.png')}, then run walk_step.py without --redraw")


if not state["letters"]:
    if os.path.exists("request.json") and os.path.exists("status.json"):
        im = json.load(open("status.json", encoding="utf-8")).get("images") or {}
        if im.get("max", 99) - im.get("used", 0) < 11:
            say(1, done=True, passed=False, do="fewer than 11 images are left: the walk needs 8 and three are kept for the key actions. Do not start it: build with --no-walk and tell the owner")
    state["letters"] = list(walk_prompt.STANDARD)
    for L in state["letters"]:
        write_prompt(L, *walk_prompt.standard(L))
    json.dump(state, open(sp, "w"))


def guide(L, w, p0, p1, act):
    """The drawings on both sides of the gap as a fourth image: without it the image model likes to draw the half of the stride with the
    near leg in front, whatever the text says (known-limits.md)."""
    pool = rep[w]["pool"]; far = lambda x, p: abs((x[1] - p + .5) % 1 - .5)
    two = [Image.open(os.path.join(bank, f"{names.index(min(pool, key=lambda x: far(x, p))[0]):02d}.png")).convert("RGBA") for p in (p0, p1)]
    gap = two[0].width // 5; o = Image.new("RGBA", (2 * two[0].width + 3 * gap, two[0].height + 2 * gap))
    for k, im in enumerate(two):
        o.paste(im, (gap + k * (im.width + gap), gap))
    o.save(os.path.join(W, f"guide_{L}.png")); act["between"] = walk_prompt.between(w, p0, p1)


def one_more(act, plan, edges=None, **why):
    """Asks for one extra grid, or stops when the limit is reached."""
    L = "IJKLMNOPQRSTUVWXYZ"[state["extra"]]
    if edges:
        guide(L, *edges, act)
    pp = write_prompt(L, act, plan); state["letters"].append(L); state["extra"] += 1; state["fills"][L] = why
    json.dump(state, open(sp, "w"))
    say(2, need=gpath(L), prompt=pp, attach=attach(L),
        do=f"generate this one extra grid, check it, save it, run this again (after it {spare()} more images for the walk). Only if no image can be made any more (the image service refuses): run this with --no-more instead", **why)


if a.without:
    if a.without not in state["letters"]:
        say(2, error=f"there is no walk grid {a.without}")
    state["letters"].remove(a.without); keep_state()
if a.no_more:
    state["closed"] = True; state["letters"] = [L for L in state["letters"] if os.path.exists(gpath(L))]; keep_state()
    if os.path.exists(os.path.join(BEST, "best.json")):  # a grid put away for a redraw that never came: the best walk still has it
        state["letters"] = sorted(set(state["letters"]) | set(json.load(open(os.path.join(BEST, "best.json")))["letters"])); keep_state()
        for L in state["letters"]:
            if not os.path.exists(gpath(L)):
                shutil.copy2(os.path.join(BEST, "grids", os.path.basename(gpath(L))), gpath(L))
    if not state["letters"]:
        say(1, done=True, passed=False, do="there is no walk grid at all: build with --no-walk and tell the owner that the walk is missing and why")
missing = [L for L in state["letters"] if not os.path.exists(gpath(L))]
if missing:
    say(2, need=[gpath(L) for L in missing], prompts=[os.path.join(W, f"prompt_walk{L}.txt") for L in missing],
        attach={L: attach(L) for L in missing},
        do="generate each grid from its prompt with its images attached in this order, run check_grid.py on it (--action walk), "
           "look at it (checklist part B), save it under the name given, then run this again. A grid that fails: redraw.py work walk<letter> --why ... --fix <name>; refused, or still bad: walk_step.py work --without <letter>")

if a.more:
    if not spare():
        say(1, error="the images for the walk are used up: run this again without --more, it finishes with the best walk it has")
    one_more(*walk_prompt.one_leg(a.more), reason=f"asked for: {a.more} leg passing")

clock()
letters = "".join(state["letters"])
bank = os.path.join(W, "proc", "bank")
mp = os.path.join(bank, "meta.json")
n = 8 * len(letters)
redrawn = [L for L in letters if os.path.exists(mp) and L in state.get("banked", "") and os.path.getmtime(gpath(L)) > os.path.getmtime(mp)]
if redrawn and os.path.exists(os.path.join(W, "paws.json")):    # a grid drawn again: its old paw marks no longer hold
    pp = os.path.join(W, "paws.json")
    old = json.load(open(pp))
    json.dump(old, open(os.path.join(W, "paws.before-redraw.json"), "w"), indent=1)
    json.dump({k: v for k, v in old.items() if k[0] not in redrawn}, open(pp, "w"), indent=1)


def follow_marks(old, new, skip):
    """One grid more can shift the common canvas by some pixels.  The paw marks already checked move along with their
    drawings: by what the same paw candidates moved, grid by grid."""
    pp = os.path.join(W, "paws.json")
    if not old or not os.path.exists(pp):
        return
    marks, shift = json.load(open(pp)), {}
    for L in {nm[0] for nm in old} - set(skip):
        d = [(q[0] - p[0], q[1] - p[1]) for nm in old if nm[0] == L and nm in new
             and len(old[nm]["candidates"]) == len(new[nm]["candidates"]) for p, q in zip(old[nm]["candidates"], new[nm]["candidates"])]
        if d:
            shift[L] = [sorted(v)[len(v) // 2] for v in zip(*d)]
    if not any(abs(c) >= 0.5 for v in shift.values() for c in v):
        return
    json.dump(marks, open(os.path.join(W, "paws.before-shift.json"), "w"), indent=1)
    for nm, v in marks.items():
        dx, dy = shift.get(nm[0], (0, 0))
        for w in ("fore", "hind"):
            v[w] = [[p[0] + dx, p[1] + dy] + list(p[2:]) for p in v.get(w) or []]
        if "ground" in v:
            v["ground"] += dy
    json.dump(marks, open(pp, "w"), indent=1)


if not os.path.exists(mp) or json.load(open(mp))["n"] != n or state.get("banked") != letters or redrawn:
    cp = os.path.join(W, "review", "candidates.json")
    before = json.load(open(cp))["frames"] if os.path.exists(cp) else None
    r = subprocess.run([sys.executable, "-B", "-I", os.path.join(HERE, "lib", "rows.py"), "walk8", "+".join(gpath(L) for L in letters),
                        os.path.join(W, "proc"), side, "per_frame=1.0", "alpha_lo=24", f"n={n}", "dur=" + ",".join(["60"] * n),
                        "lock=0", "grid=2x4", "name=bank"], capture_output=True, text=True)
    if r.returncode:
        say(1, error="cutting the walk grids failed", tail=(r.stdout + r.stderr)[-800:])
    r = subprocess.run([sys.executable, "-B", "-I", os.path.join(HERE, "paw_candidates.py"), bank, os.path.join(W, "review"),
                        "--letters", letters, "--facing", facing], capture_output=True, text=True)
    if r.returncode:
        say(1, error="paw candidates failed", tail=(r.stdout + r.stderr)[-800:])
    follow_marks(before, json.load(open(cp))["frames"], redrawn)
    state["banked"] = letters; json.dump(state, open(sp, "w"))

names = [f"{L}{i}" for L in letters for i in range(8)]
cand = json.load(open(os.path.join(W, "review", "candidates.json")))["frames"]
pj = os.path.join(W, "paws.json")
have = json.load(open(pj)) if os.path.exists(pj) else {}
todo = [nm for nm in names if nm not in have]
if todo:
    draft = dict(have)
    for nm in todo:                                  # a starting point only: the proposed marks split by position
        c = sorted(zip(cand[nm]["candidates"], cand[nm].get("pairs") or [""] * 9), key=lambda p: p[0][0], reverse=(facing == "right")); two = len(c) == 4
        draft[nm] = dict(fore=[p for k, (p, w) in enumerate(c) if (k < 2 if two else w == "fore")], hind=[p for k, (p, w) in enumerate(c) if (k >= 2 if two else w == "hind")],
                         ground=cand[nm]["ground"], unchecked=True)
    json.dump(draft, open(os.path.join(W, "paws.draft.json"), "w"), indent=1)
    sheets = sorted({(names.index(nm)) // 4 + 1 for nm in todo})
    say(2, need=pj, frames_to_check=todo, sheets=[os.path.join(W, "review", f"sheet_{k}.jpg") for k in sheets],
        draft=os.path.join(W, "paws.draft.json"),
        do="open every sheet, check each frame's marks as references/walk.md, part 2, says, and save the checked result as paws.json (same format as the draft, "
           "without \"unchecked\"). The draft holds every proposed mark, put into front and hind by its place alone: take out what is no paw, add the paws that are "
           "missing (mostly one behind another leg). Every pair has two marks, or none when nothing of its second leg can be seen.")

# "near" from the prompt each grid was drawn from
labels = {}
for nm in names:
    v = dict(have[nm]); v.pop("unchecked", None)
    plan = json.load(open(os.path.join(W, f"plan_{nm[0]}.json")))["near"][int(nm[1:])]
    v["near"] = dict({k: s for k, s in plan.items() if s}, **(v.get("near") or {}))
    labels[nm] = v
sheets_of = lambda z: [os.path.join(W, "review", f"sheet_{k}.jpg") for k in sorted({names.index(d["drawing"]) // 4 + 1 for d in z if d["drawing"] in names})]
wrong = which_leg.unclear(have, labels, names)
if wrong:
    say(2, need=pj, marks_to_correct=wrong, sheets=sheets_of(wrong),
        do="these paw marks cannot be used as they are. Look at each drawing on its sheet, write into paws.json what stands under \"write\", all of them at once, then run this again. It costs no image")
# the drawing in which one leg passes behind the other is the one that is left out most easily, and without it the paw jumps there
empty = [dict(drawing=nm, pair=w) for nm in names for w in ("fore", "hind") if not have[nm].get(w) and nm + w not in state.setdefault("empty_seen", [])]
if empty:                                                # asked once
    state["empty_seen"].extend(d["drawing"] + d["pair"] for d in empty); keep_state()
    say(2, need=pj, pairs_without_marks=empty, sheets=sheets_of(empty),
        do="these pairs have no marks. Look at each on its sheet once more: a strip of the second paw is mostly to be seen beside the leg in front of it. Then mark both paws, the hidden one where its toes must be (\"a\" when it "
           "is in the air). Nothing of it to be seen at all: leave the pair empty. Run this again either way; it costs no image")
by_eye = lambda d: d["pair"] in (have[d["drawing"]].get("near") or {})
asked = state.setdefault("near_seen", [])
odd = [d for d in which_leg.doubts(labels, names, bank, facing) if not by_eye(d) and d["drawing"] + d["pair"] not in asked]
# a pair that is the other way round than in the drawings next to it: asked even where it was already answered, because then one of the answers is wrong
turn = [d for d in which_leg.out_of_order(labels, names, facing) if f"{d['drawing']}{d['pair']} order" not in asked]
asked.extend(f"{d['drawing']}{d['pair']} order" for d in turn)
odd += [d for d in turn if not any((o["drawing"], o["pair"]) == (d["drawing"], d["pair"]) for o in odd)]
odd = [d for d in which_leg.whole_grids(odd, labels, names) if not d["why"].startswith("the same grid") or not by_eye(d) and d["drawing"] + d["pair"] not in asked]
if odd:                                                  # asked once for each drawing; what is not changed then is taken as right
    asked.extend(d["drawing"] + d["pair"] for d in odd); keep_state(); big = []
    for k in range(0, len(odd), 12):
        big.append(os.path.join(W, "review", f"which-leg-{k // 12 + 1}.jpg")); which_leg.picture(odd[k:k + 12], labels, names, bank, facing, big[-1])
    say(2, need=pj, which_leg_is_near=[dict(d, now=labels[d["drawing"]]["near"][d["pair"]]) for d in odd], pictures=big,
        do="open these pictures. In each drawing a ring marks the paw that counts as the near leg now. Go up from that paw: the near leg is the one whose shoulder or thigh lies ON TOP of the body, the markings of the flank run on "
           "into it and no edge crosses it; the far leg comes out from behind, the lower edge of the belly runs across its top. Go by that alone, not by which leg or paw is darker or greyer, and not by the prompt: the image model often "
           "swaps the legs of a whole grid. Is the ring on the wrong leg, write into paws.json for that drawing \"near\": {\"fore\": \"front\"} or \"back\" (\"hind\" for the hind pair); front = towards the head. Is it right, leave it. "
           "It costs no image, and one drawing left wrong spoils the walk. Then run this again")
json.dump(labels, open(os.path.join(W, "paws.used.json"), "w"), indent=1)

n_out = 24
md5 = lambda p: hashlib.md5(open(p, "rb").read()).hexdigest() if os.path.exists(p) else ""
KEEP = ["out", "review", os.path.join("proc", "bank"), "paws.json", "paws.used.json", "choices.json", "report.json", "check.json", "every-frame.jpg"] + [f"legs-walk-{n}.jpg" for n in range(1, 5)]


def copy(src, dst):
    if os.path.isdir(dst):
        shutil.rmtree(dst)
    if os.path.isdir(src):
        shutil.copytree(src, dst)                        # with the old times: a restored grid must not look like a new drawing
    elif os.path.exists(src):
        os.makedirs(os.path.dirname(dst), exist_ok=True); shutil.copy2(src, dst)


def hand_marks():
    """What you decide by looking: the paw marks and the choice of drawings, as they are now."""
    return [md5(os.path.join(W, "paws.json")), md5(os.path.join(W, "choices.json"))]


def keep_best(score, faults):
    shutil.rmtree(BEST, ignore_errors=True); os.makedirs(BEST)
    for n in KEEP:
        copy(os.path.join(W, n), os.path.join(BEST, n))
    for L in letters:
        copy(gpath(L), os.path.join(BEST, "grids", os.path.basename(gpath(L))))
    json.dump(dict(letters=list(letters), score=round(score, 3), faults=faults), open(os.path.join(BEST, "best.json"), "w"), indent=1)


def back_to_best():
    """The drawings, marks and choices of the best walk again; a grid that made it worse goes into the archive.  Returns those grids."""
    best = json.load(open(os.path.join(BEST, "best.json"))); AR = os.path.join(a.work, "archive"); os.makedirs(AR, exist_ok=True)
    lp = os.path.join(AR, "log.json"); log = json.load(open(lp, encoding="utf-8")) if os.path.exists(lp) else []; gone = []
    for L in sorted(set(letters) | set(best["letters"])):
        old, new = os.path.join(BEST, "grids", os.path.basename(gpath(L))), gpath(L)
        if md5(old) == md5(new):
            continue
        if os.path.exists(new):
            stem = os.path.basename(new)[:-4]; n = 1
            while os.path.exists(os.path.join(AR, f"{stem}-{n}.png")):
                n += 1
            shutil.move(new, os.path.join(AR, f"{stem}-{n}.png")); gone.append(stem)
            log.append(dict(image=stem, kept_as=os.path.join("archive", f"{stem}-{n}.png"), why="the walk was worse with it", asked=False,
                            at=datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")))
        copy(old, new)
    json.dump(log, open(lp, "w", encoding="utf-8"), ensure_ascii=False, indent=1)
    for n in KEEP:
        copy(os.path.join(BEST, n), os.path.join(W, n))
    state["letters"] = best["letters"]; state["banked"] = "".join(best["letters"]); keep_state()
    return gone


state.setdefault("near_changed", 0)
bp = os.path.join(BEST, "best.json")
best = json.load(open(bp)) if os.path.exists(bp) else None
if best:                                                 # near and far were mixed up in it: a walk that shows the wrong leg is no measure for the next one
    legs = lambda p: {nm: v.get("near") for nm, v in json.load(open(p)).items() if nm in names}
    was = legs(os.path.join(BEST, "paws.used.json"))
    if any(was[nm] != labels[nm]["near"] for nm in was if nm in labels):
        state["near_changed"] += 1; keep_state()
        shutil.rmtree(BEST + ".wrong-legs", ignore_errors=True); os.rename(BEST, BEST + ".wrong-legs"); best = None
same_grids = best and best["letters"] == list(letters) and all(md5(gpath(L)) == md5(os.path.join(BEST, "grids", os.path.basename(gpath(L)))) for L in letters)
by_hand = same_grids and hand_marks() != [md5(os.path.join(BEST, "paws.json")), md5(os.path.join(BEST, "choices.json"))]
ch_path = os.path.join(W, "choices.json"); minutes = state["minutes"]
a.minutes += 30 if state["near_changed"] else 0          # the walks built with the wrong legs were no fair try
time_left = a.minutes - minutes
note = {}
if by_hand and os.path.exists(ch_path):                  # drawings taken out by eye stay out in every later build
    now, was = (json.load(open(q)) if os.path.exists(q) else {} for q in (ch_path, os.path.join(BEST, "choices.json")))
    never = state.setdefault("never", dict(not_fore=[], not_hind=[]))
    for k in never:
        never[k] = sorted((set(never[k]) | set(now.get(k, [])) - set(was.get(k, []))) & set(now.get(k, [])))
if not same_grids and os.path.exists(ch_path):           # new drawings: what was tried out with the old ones does not bind them, what you took out by eye does
    json.dump(dict(walk_tune.EMPTY, **json.loads(json.dumps(state.get("never") or {}))), open(ch_path, "w"), indent=1)
if same_grids and not by_hand:                           # nothing is new since the best walk was built
    res = json.load(open(os.path.join(W, "check.json"))); rep = json.load(open(os.path.join(W, "report.json"))); score = best["score"]
else:
    limit = state.setdefault("tune_minutes", min(25.0, max(8.0, time_left))); keep_state()      # the same in every slice
    try:
        res, rep, score = walk_tune.tune(W, letters, facing, a.tries, a.jobs, say=lambda t: print(t, file=sys.stderr, flush=True),
                                         minutes=limit, slice_min=a.slice, began=BEGAN, hold=bool(by_hand), never=json.loads(json.dumps(state.get("never") or {})),
                                         hole=0.35 if spare() and time_left > 0 else None,      # a third of a stride without a drawing: first the drawing, then the trying out
                                         tell=lambda n, m: job.report("walk", n, m, f"正在挑走路的画面，试了 {n} 种搭法" if n else "正在合成走路"))
        failed = ""
    except walk_tune.Pause:
        say(2, again=True, do="not through yet, and nothing is wrong: run the same command again at once, it goes on where it stopped (a few times in all). There is nothing to look at or to draw before that")
    except RuntimeError as e:
        failed = str(e)
        if not best:
            say(1, error="walk.py failed", tail=failed)
    state.pop("tune_minutes"); keep_state()
    if not failed:
        res = walk_tune.check_walk.check(os.path.join(W, "out"))[0]; F = res[2]; res = res[1]
        walk_tune.check_walk.sheet(F, os.path.join(W, "every-frame.jpg"), {i for f in res["faults"] + res["must_look"] for i in f["frames"] if len(f["frames"]) < len(F)})
        review.leg_sheets("walk", F, W)
        json.dump(res, open(os.path.join(W, "check.json"), "w"), indent=1)
    # what was decided by eye counts more than the score, as long as the program finds no fault in it
    if not failed and (not best or score < best["score"] or by_hand and not res["faults"]):
        keep_best(score, [f["text"] for f in res["faults"]])
    else:
        if by_hand:
            copy(os.path.join(W, "paws.json"), os.path.join(W, "paws.not-better.json")); copy(os.path.join(W, "choices.json"), os.path.join(W, "choices.not-better.json"))
        gone = back_to_best(); letters = "".join(state["letters"])
        note = dict(back_to_the_best=("walk.py could not build it: " + failed[-300:]) if failed else f"this walk was worse than the best so far ({score:.2f} against {best['score']:.2f}; 0 is clean), so the best one is in place again",
                    put_into_the_archive=gone)
        for L in {g[4] for g in gone}:
            if state["fills"].get(L, {}).get("leg"):
                state.setdefault("useless", []).append(state["fills"][L]["leg"])
        res = json.load(open(os.path.join(W, "check.json"))); rep = json.load(open(os.path.join(W, "report.json"))); score = best["score"]
    minutes = clock(); time_left = a.minutes - minutes

faults, must = res["faults"], res["must_look"]
sheet = os.path.join(W, "every-frame.jpg")
summary = dict(grids=len(letters), extra_grids=state["extra"], redrawn=redrawn_so_far(), images_left_for_the_walk=spare(), minutes=round(minutes), stride_px=rep["stride_px"],
               frames=os.path.join(W, "out"), changed_drawings=json.load(open(ch_path)), **note)
tell = lambda z: [dict(fault=f["text"], frames=f["frames"], why=f["why"]) for f in z]
if not faults:
    say(0, done=True, passed=True, result=summary, must_look=tell(must), look_at=res["look_at"], sheet=sheet,
        do="now look yourself, as references/checklist.md part C says: every frame on the sheet, enlarged, then the walk at normal speed." +
           (" The frames under must_look are only a little over a limit: do not draw anything again for them, the reviewer decides (references/review.md)" if must else ""))
if spare() and time_left > 0:
    gaps = sorted(((rep[w]["largest_gap"], w) for w in ("fore", "hind") if (rep[w]["largest_gap"] > 0.2 or len(rep[w]["used"]) < 8) and w not in state.get("useless", [])), reverse=True)
    if gaps:                                             # first the part of the stride no usable drawing covers
        gap, w = gaps[0]; p0, p1 = rep[w].get("gap_from_to", [0.0, 0.5])
        off = 0.25 if w == "fore" else 0.0               # pair phase -> gait time
        span = min((p1 - p0) % 1.0 or 1.0, 0.30); t0 = (p0 + off - 0.02) % 1.0
        one_more(*walk_prompt.grid(t0, t0 + span + 0.04, w), edges=(w, p0, p0 + span) if span == (p1 - p0) % 1.0 else None, leg=w, reason=f"{w} legs: {gap:.2f} of the stride has no usable drawing", faults=tell(faults), **note)
    worst = {}                                           # which leg is wrong most: draw that one passing again
    for f in faults:
        for i, who, v in f["where"]:
            w = who.split()[-1]; off = n_out // 4 if w == "fore" else 0; q = ((i - off) % n_out) / n_out
            leg = who if " " in who else ("far " if 0.1 <= q < 0.5 else "near ") + w     # the one in the air then
            leg = leg.replace("fore", "front"); worst[leg] = worst.get(leg, 0) + v
    worst = {k: v for k, v in worst.items() if k not in state.get("useless", [])}        # one more grid of that leg did not help before
    if worst:
        leg = max(worst, key=worst.get)
        one_more(*walk_prompt.one_leg(leg), leg=leg, reason=f"the walk does not pass yet, most of it around the {leg} leg", faults=tell(faults), **note)
if state.get("last_look") != state["near_changed"]:       # nobody gives up on a walk whose near and far legs have not been looked at once more
    state["last_look"] = state["near_changed"]; keep_state(); seen, z = set(), []
    for i, w in ((i, w) for f in faults for i in f["frames"] for w in ("fore", "hind")):
        for d in rep[w]["frames"][(i - (n_out // 4 if w == "fore" else 0)) % n_out].split("+"):
            if (d, w) not in seen and len(labels[d].get(w) or []) == 2:
                seen.add((d, w)); z.append(dict(drawing=d, pair=w, frame=i))
    z.sort(key=lambda d: (d["pair"], d["drawing"])); big = []
    for k in range(0, len(z), 12):
        big.append(os.path.join(W, "review", f"last-look-{k // 12 + 1}.jpg")); which_leg.picture(z[k:k + 12], labels, names, bank, facing, big[-1])
    if big:
        say(2, last_look=z, pictures=big, legs=[os.path.join(W, f"legs-walk-{k}.jpg") for k in range(1, 5)], faults=tell(faults), result=summary, need=pj,
            do="the walk does not pass yet. Before it is left out, look once more, one drawing after the other: these are the drawings of the frames with a fault, a ring marks the paw that counts as the near leg. The near leg lies ON TOP of the "
               "body, the lower edge of the belly runs across the top of the far one. Look at the sheets under \"legs\" too: a leg that has the stripes or the colour of the other one in a frame or two is a swapped pair. Two frames with "
               "swapped legs are enough to spoil a walk, and correcting them costs no image. A ring on the wrong leg: \"near\" for that drawing in paws.json. A paw whose heel is up is \"a\", not \"p\". Write into log.md what you saw for each "
               "drawing, then run this again, also when nothing was wrong")
say(1, done=True, passed=False, result=summary, faults=tell(faults), sheet=sheet,
    do="this walk must not be packed, and no more images or time go into it. Look once more at the paw marks of the drawings used at these frames (report.json, \"frames\"; a paw "
       "whose heel is up is \"a\", not \"p\"); a mark is wrong: correct paws.json and run this once more, it costs no image. Still not passed: build with --no-walk; the pack then "
       "says that the walk is missing and why, and you tell the owner")
