#!/usr/bin/env python3
"""Draw one image again, the one official way: nothing is overwritten, moved or deleted by hand.

  python3 redraw.py <work_dir> <image> --why "one sentence" [--fix NAME ...] [--feedback "what you saw, or the owner's words"] [--owner]
  python3 redraw.py <work_dir> <image> --why "one sentence" --use work/archive/<image>-2.png

<image>: base-front, base-side, an action grid (wait8, turn8, ...) or a walk grid (walkE, walkE-left).
It keeps the old image and its prompt in work/archive/ (work/archive/log.json says when and why), writes the new prompt, and
prints what to attach and where to save.  Then generate the image as usual: gen_image.py finds the place free.
A new base makes everything drawn from it useless: those images are put into the archive too.
--feedback goes into the prompt word for word: for a base the owner's words, for a grid what you saw and what it should be, in one or
two sentences.  A fault that has no --fix name of its own (a tail on the wrong side) is only cured this way.
--owner: the owner has just said that a base does not look like the pet; --feedback then holds the owner's words.
--use brings an earlier picture back into place (the one there now goes into the archive); no image is drawn.  Do this when a new
picture is worse than the one before, and when the limit is reached: go on with the best of them, never with the last because it is the last.
--fix takes the names of make_prompt.py (background, extra-limb, identity, ...); at most two redraws per grid, two redraws
of a base before the owner is asked and after each answer, three answers in all; walk grids share the allowance of walk_step.py with its extra grids.  In a job folder the last three images are
kept for the key actions (idle8, wait8, turn8, blink2), and the app is told what is drawn again.
Exit code: 0 go on, 2 wrong use, 3 the limit for this image is reached: for a base take the best picture
so far (--use) and ask the owner; for a grid use the fallback named in the actions file and report it.  In a job folder the count starts
again when the app starts the job again after a limit was reached.
"""
import argparse, datetime, glob, json, os, re, shutil, subprocess, sys

HERE = os.path.dirname(os.path.abspath(__file__)); sys.path.insert(0, HERE)
import make_prompt  # noqa: E402

KEY = ("idle8", "wait8", "turn8", "blink2"); WALK_MORE = 4; PICTURE_ONLY = {"background", "halo", "clipped"}

ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
ap.add_argument("work"); ap.add_argument("image"); ap.add_argument("--why", required=True)
ap.add_argument("--fix", nargs="*", default=[], choices=sorted(make_prompt.FIX)); ap.add_argument("--feedback", default="")
ap.add_argument("--owner", action="store_true"); ap.add_argument("--use")
a = ap.parse_args()
W = a.work; name = a.image[:-4] if a.image.endswith(".png") else a.image
base = name.startswith("base-"); walk = re.fullmatch(r"walk([A-Z])(-left|-right)?", name)
path = os.path.join(W, name + ".png") if base else os.path.join(W, "grids", name + ".png")
AR = os.path.join(W, "archive"); os.makedirs(AR, exist_ok=True); lp = os.path.join(AR, "log.json")
log = json.load(open(lp, encoding="utf-8")) if os.path.exists(lp) else []
if a.use and walk:
    sys.exit(print("walk_step.py keeps the best walk and goes back to it by itself; --use is for bases and action grids") or 2)
NEVER_KEPT = not a.use and not os.path.exists(path)      # it failed its check before it was saved: the next try still needs the corrections in its prompt
if NEVER_KEPT and not (a.fix or a.feedback):
    sys.exit(print(f"there is no {path}: say what was wrong with the image that was not kept (--fix, --feedback), and the prompt is written again with that") or 2)


def read(p, default):
    return json.load(open(p, encoding="utf-8")) if os.path.exists(p) else default


in_job = os.path.exists("request.json") and os.path.exists("status.json"); st = read("status.json", {}) if in_job else {}; run = st.get("runs", 0)
no = sum(read(f, {}).get("choice") == "no" for f in glob.glob(os.path.join("answers", "likeness*.json"))) if in_job else 0
if a.owner and not (base and a.feedback):
    sys.exit(print("--owner is for the two bases, with the owner's words as --feedback") or 2)
if a.owner and in_job and no <= max((e.get("answers", 0) for e in log if e["image"] == name), default=0):
    sys.exit(print("--owner: the owner has not said no to the last pictures (no such answer in answers/). Leave --owner out when it is your own judgement") or 2)
most = 2; since = 0                                      # the count starts after the last ...
for k, e in enumerate(log):
    if e.get("owner") if base else e["asked"] and e["image"].startswith("base-"):
        since = k + 1                                    # ... answer of the owner (a base), new base (a grid)
    if in_job and e.get("limit") == name and e.get("run", 0) < run:
        since = k + 1                                    # ... limit reached in an earlier run of this job
rounds = 0 if a.owner else sum(e["asked"] and e["image"] == name for e in log[since:])


def limit(text):
    log.append(dict(image="", limit=name, asked=False, why="limit reached", run=run)); json.dump(log, open(lp, "w", encoding="utf-8"), ensure_ascii=False, indent=1)
    print(text); sys.exit(3)


if a.owner and not in_job and sum(bool(e.get("owner")) and e["image"] == name for e in log) >= 2:
    limit("the owner has now said no three times: stop and say that the likeness was not reached")
if rounds >= most and not a.use:
    had = [path] + [q for q in (os.path.join(W, e["kept_as"]) for e in log if e["image"] == name and e.get("kept_as")) if os.path.exists(q)]
    limit(f"{name} was drawn again {rounds} times already (limit {most}). " +
          ("Take the best of these and ask the owner whether it looks like the pet; this is no reason to fail the job: " + ", ".join(had) +
           f"\n  to bring it into place: redraw.py {W} {name} --use <file> --why \"the best of {len(had)}\""
           if base else "Use the fallback of this action, or leave it out, and say so in the report."))
if walk and not a.use and a.fix and set(a.fix) <= {"sequence"} and "ABCDEFGH".find(walk.group(1)) >= 0:
    lack = [L for L in "ABCDEFGH" if not os.path.exists(os.path.join(W, "grids", f"walk{L}{walk.group(2) or ''}.png"))]
    if lack:                                             # a grid that skips a step is what the others are for
        print(f"not drawn again: a walk grid need not be an even row of steps. Draw the others first ({', '.join(lack)}); walk_step.py picks the best drawings of all of them and asks for the part of the stride that is missing."); sys.exit(3)
if walk and not a.use:                                  # extra grids and walk grids drawn again come out of one allowance
    sfx = walk.group(2) or ""; sp = os.path.join(W, "walk" + sfx, "state.json"); extra = json.load(open(sp))["extra"] if os.path.exists(sp) else 0
    # a grid drawn again only because of its background or its edge has no new pose in it: it does not come out of the walk's allowance
    if extra + sum(1 for e in log[since:] if e["asked"] and re.fullmatch("walk[A-Z]" + sfx, e["image"]) and not (e.get("fix") and set(e["fix"]) <= PICTURE_ONLY)) >= WALK_MORE:
        print(f"the walk has had its {WALK_MORE} further images. " + ("Run walk_step.py again: it goes on with the best walk so far." if os.path.exists(os.path.join(W, "walk" + sfx, "best", "best.json"))
              else f"Go on without this grid: walk_step.py {W} --without {walk.group(1)}")); sys.exit(3)
if in_job and not base and not a.use and name not in KEY:
    im = st.get("images") or {}
    if im.get("max", 99) - im.get("used", 0) <= 3:
        print("the last three images are kept for " + ", ".join(KEY) + ". Use the fallback of this action, or leave it out, and say so in the report."); sys.exit(3)


def acts_title(n):
    return dict(idle8="待机", blink2="眨眼", wait8="等你", work8="干活", wave8="打招呼", waveA8="打招呼", lick8="舔毛", lickA8="舔毛", review8="看一看", pant8="吐舌头", turn8="转身",
                stretch8="伸懒腰", lie8="躺下", roll8="打滚", fail8="出错了", jump8="做完了").get(n, "这张图")


def put_away(p, asked, why):
    if not os.path.exists(p):
        if asked and NEVER_KEPT and p == path:           # counted like any other try
            log.append(dict(image=name, kept_as=None, why=why, asked=True, fix=sorted(a.fix), run=run, at=datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")))
            json.dump(log, open(lp, "w", encoding="utf-8"), ensure_ascii=False, indent=1)
        return
    stem = os.path.basename(p)[:-4]; n = 1 + sum(e["image"] == stem for e in log); to = os.path.join(AR, f"{stem}-{n}.png")
    while os.path.exists(to):
        n += 1; to = os.path.join(AR, f"{stem}-{n}.png")
    os.rename(p, to)
    log.append(dict(image=stem, kept_as=os.path.relpath(to, W), why=why, asked=asked, fix=sorted(a.fix) if asked else [], run=run, **(dict(owner=True, answers=no) if a.owner and asked else {}), at=datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")))
    json.dump(log, open(lp, "w", encoding="utf-8"), ensure_ascii=False, indent=1)


if a.use and (not os.path.exists(a.use) or os.path.dirname(os.path.realpath(a.use)) != os.path.realpath(AR) or not re.fullmatch(re.escape(name) + r"-\d+\.png", os.path.basename(a.use))):
    sys.exit(print(f"--use takes a picture of {name} from {AR}") or 2)
put_away(path, not a.use, a.why)
if a.use:
    shutil.copy2(a.use, path)
gone = []
if base:                                                # what was drawn from this base
    side_only = name.startswith("base-side"); acts = {}
    for f in sorted(glob.glob(os.path.join(make_prompt.REF, "actions-*.json"))):
        acts.update(json.load(open(f, encoding="utf-8"))["actions"])
    for p in ([] if side_only else [os.path.join(W, "base-side.png")]) + sorted(glob.glob(os.path.join(W, "grids", "*.png"))):
        stem = os.path.basename(p)[:-4]
        if not side_only or stem.startswith("walk") or acts.get(stem, {}).get("view") == "side":
            gone.append(stem); put_away(p, False, f"drawn from the old {name}")
    for d in glob.glob(os.path.join(W, "walk*")):
        if os.path.isdir(d) and gone:
            to = os.path.join(AR, f"{os.path.basename(d)}-{len(log)}"); shutil.move(d, to)
if a.use:
    print(f"{a.use} is in place again as {path}" + ("; also put into the archive, they were drawn from the other picture: " + ", ".join(gone) if gone else "")); sys.exit(0)
if walk:
    cmd = [sys.executable, "-B", os.path.join(HERE, "walk_step.py"), W, "--redraw", walk.group(1)] + (["--facing", walk.group(2)[1:]] if walk.group(2) else [])
    cmd += (["--feedback", a.feedback] if a.feedback else []) + (["--fix"] + a.fix if a.fix else [])
else:
    pp = os.path.join(W, "prompts", name + ".txt"); os.makedirs(os.path.dirname(pp), exist_ok=True)
    cmd = [sys.executable, "-B", os.path.join(HERE, "make_prompt.py"), os.path.join(W, "pet.json"), name, "--out", pp]
    cmd += (["--fix"] + a.fix if a.fix else []) + (["--feedback", a.feedback] if a.feedback else [])
r = subprocess.run(cmd, capture_output=True, text=True)
print((r.stderr + r.stdout).strip())
if r.returncode not in (0, 2 if walk else 0):
    sys.exit(2)
if gone:
    print("also put into the archive, they were drawn from the old picture: " + ", ".join(gone))
job = os.path.join(HERE, "job.py")
if os.path.exists("request.json"):                      # job folder: the app shows what happens
    title = "定妆照" if base else "走路的一张图" if walk else "“" + acts_title(name) + "”"
    said = f"按你说的重画{title}" if a.owner else f"{title}没画好，正在重画"
    subprocess.run([sys.executable, "-B", job, ".", "step", "base" if base else "walk" if walk else "actions", "-m", said], capture_output=True)
print("drawn again after the owner's answer" if a.owner else f"redraw {rounds + 1} of at most {most} for {name}")
