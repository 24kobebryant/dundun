#!/usr/bin/env python3
"""Walk, step 3: a finished walk that check_walk.py refuses because ONE drawing does not fit in its place: try other drawings
there, judge every try with the same check, and keep a change only when the walk gets better.  No image is generated.
A walk without faults but with frames that somebody has to look at ("must_look") gets a few tries too: it is cheap to be rid of them.

  python3 walk_tune.py <walk_dir> --letters ABCDEFGH [--facing left|right] [--tries 24] [--jobs 1] [--minutes 25]

<walk_dir> is work/walk: proc/bank, paws.used.json.  Writes out/ (the best walk found), report.json (walk.py's report of it)
and choices.json (what was changed, used again the next time).  A try takes one to two minutes.  Every try is written to
tries.json: stopped half way, by whatever, it goes on where it was when it is started again.  With --slice 7 it stops by itself
within about 7 minutes (exit code 2): start it again until it is through.
Exit code: 0 the walk passes, 2 not through yet, 1 it does not pass; then the faults that are left are printed: they need new drawings.
"""
import argparse, concurrent.futures as cf, glob, hashlib, itertools, json, os, shutil, subprocess, sys, threading, time

HERE = os.path.dirname(os.path.abspath(__file__)); sys.path.insert(0, HERE)
import check_walk  # noqa: E402

EMPTY = dict(not_fore=[], not_hind=[], set_fore={}, set_hind={}, max_rms=16, reach=1.0)
SHORTER = (0.85, 0.7)                                    # the length of the steps is read off the widest drawings; one that strides out too far makes all others misfits
WIDER = 24                                               # max_rms: how far (pixels) a drawing may be bent to fit its moment. 16 looks best; when that leaves too few drawings, 24
LOOK_TRIES = 6                                           # so many tries for frames that only have to be looked at


def worth(res, rep=None):
    """How far a judged walk is from a clean one: 0 is clean.  A walk without faults is always better than one with a fault."""
    bad = sum(sum(v - 0.9 for _, _, v in f["where"]) if f["where"] else 3.0 for f in res["faults"])
    look = sum(v - 0.9 for f in res["must_look"] for _, _, v in f["where"])
    return (100.0 if res["faults"] else 0.0) + bad + look + (0.5 * rep["standing_paws_too_far"] if rep else 0.0)


def command(W, letters, facing, ch, out, extra=()):
    cmd = [sys.executable, "-B", os.path.join(HERE, "walk.py"), os.path.join(W, "proc", "bank"), os.path.join(W, "paws.used.json"), out,
           "--letters", letters, "--facing", facing, "--max-rms", str(ch.get("max_rms", 16)), "--reach", str(ch.get("reach", 1.0))] + list(extra)
    for w in ("fore", "hind"):
        cmd += [f"--not-{w}", ",".join(ch["not_" + w]), f"--set-{w}", ",".join(f"{j}:{n}" for j, n in ch["set_" + w].items())]
    return cmd


def cast(W, letters, facing, ch, extra=()):
    """Which drawing every frame gets with these choices, as a text; None when that cannot be told.  Two sets of choices that come to the
    same drawings in the same frames are the same walk: leaving a drawing out and naming the one that takes its place, say."""
    r = subprocess.run(command(W, letters, facing, ch, os.devnull, extra) + ["--cast-only"], capture_output=True, text=True)
    try:
        rep = json.loads(r.stdout[r.stdout.index("{"):])
        return json.dumps([ch.get("reach", 1.0), rep["canon"], rep["fore"]["frames"], rep["hind"]["frames"]])
    except (ValueError, KeyError):
        return None


def build(W, letters, facing, ch, name, extra=()):
    """One build with these choices: (score, what the check says, walk.py's report, folder, error)."""
    out = os.path.join(W, name); shutil.rmtree(out, ignore_errors=True)
    r = subprocess.run(command(W, letters, facing, ch, out, extra), capture_output=True, text=True)
    try:
        rep = json.loads(r.stdout[r.stdout.index("{"):])
        res = check_walk.check(out)[0][1]
    except (ValueError, OSError, IndexError):
        return 1e9, dict(faults=[], must_look=[]), None, out, (r.stdout + r.stderr)[-800:]
    return worth(res, rep), res, rep, out, ""


class Pause(Exception):
    """The time of this call is used up; everything done so far is in tries.json."""


class Tries:
    """All builds of one set of drawings and marks.  The search below always goes the same way, so after an interruption it is simply done
    again from the start: a build that is in tries.json costs nothing.  Only the frames of the best one are kept (out.best)."""

    def __init__(self, W, letters, facing, extra, slice_min, began=None):
        self.W, self.letters, self.facing, self.extra = W, letters, facing, list(extra); self.path = os.path.join(W, "tries.json"); self.lock = threading.Lock()
        h = hashlib.md5(json.dumps([letters, facing, self.extra]).encode())
        for f in sorted(glob.glob(os.path.join(W, "proc", "bank", "*.png"))) + [os.path.join(W, "paws.used.json")] + sorted(glob.glob(os.path.join(HERE, "lib", "walk", "*.py"))) + [os.path.join(HERE, n) for n in ("walk.py", "check_walk.py")]:
            h.update(open(f, "rb").read())
        self.of = h.hexdigest(); old = {}
        try:
            old = json.load(open(self.path))
        except (OSError, ValueError):
            pass
        self.known = old["tries"] if old.get("of") == self.of else {}
        self.stop = (began or time.time()) + 60 * slice_min if slice_min else None; self.new = 0; self.spent = 0.0

    def build(self, ch, name):
        k = key(ch)
        if k not in self.known:
            if self.stop and self.new and time.time() + max((v["took"] for v in list(self.known.values())[-6:]), default=0) > self.stop:
                raise Pause()                            # the next one would not be through in time
            t = time.time(); sig = cast(self.W, self.letters, self.facing, ch, self.extra)
            same = next((v for v in list(self.known.values()) if sig and v.get("cast") == sig), None)
            if same:                                     # the same drawings in the same frames as a build before: it is that walk
                got = (*same["got"], None, "")
            else:
                self.new += 1; got = build(self.W, self.letters, self.facing, ch, name, self.extra)
                if got[2] is None:
                    return got
            with self.lock:
                self.known[k] = dict(got=got[:3], took=time.time() - t, cast=sig); new = self.path + ".new"
                json.dump(dict(of=self.of, tries=self.known), open(new, "w")); os.replace(new, self.path)
            if same:
                shutil.rmtree(os.path.join(self.W, name), ignore_errors=True)
        else:
            shutil.rmtree(os.path.join(self.W, name), ignore_errors=True); got = (*self.known[k]["got"], None, "")
        with self.lock:
            self.spent += self.known[k]["took"]
        return got

    def keep(self, got, ch):
        """The frames of the best walk so far, in out.best."""
        d = os.path.join(self.W, "out.best"); mark = d + ".json"
        if got[3]:
            if os.path.exists(mark):
                os.remove(mark)
            shutil.rmtree(d, ignore_errors=True); os.rename(got[3], d); json.dump([self.of, key(ch)], open(mark, "w"))

    def frames(self, ch):
        d = os.path.join(self.W, "out.best"); mark = d + ".json"
        if not (os.path.isdir(d) and os.path.exists(mark) and json.load(open(mark)) == [self.of, key(ch)]):
            self.keep(build(self.W, self.letters, self.facing, ch, "out.try", self.extra), ch)
        os.remove(mark); return d


def key(ch):
    return json.dumps(ch, sort_keys=True)


def ideas(rep, faults, ch, n=24):
    """Changes that could mend the faults: the first idea for each of them, the worst fault first, then the second for each, and so on.  (Four
    ideas for one stubborn fault, round after round, once used up all the tries while three easy ones waited.)"""
    lists = []
    for i, who, v in sorted((x for f in faults for x in f["where"]), key=lambda x: -x[2]):
        out = []; lists.append(out)
        w = who.split()[-1]; off = n // 4 if w == "fore" else 0
        at = lambda j: rep[w]["frames"][(j - off) % n]
        pool = rep[w]["pool"]; phi = dict(pool)
        for j in (i, (i - 1) % n, (i + 1) % n):
            now = at(j); q = ((j - off) % n) / n
            if "+" not in now and now not in ch["not_" + w]:
                out.append(("not", w, now))
            near = sorted((x for x, _ in pool if x not in now.split("+") and x not in ch["not_" + w]), key=lambda x: abs((phi[x] - q + .5) % 1 - .5))
            out += [("set", w, j, x) for x in near[:3] if abs((phi[x] - q + .5) % 1 - .5) < 0.08]
            a, b = at((j - 1) % n), at((j + 1) % n)
            if "+" not in a + b and a != b:                  # one drawing twice in a row: a paw that stops and then jumps, so between the two comes first
                out.insert(0 if now in (a, b) else len(out), ("set", w, j, a + "+" + b))
    return list(dict.fromkeys(x for row in itertools.zip_longest(*lists) for x in row if x))


def together(ch, good):
    """The changes that helped, best first, all at once as long as they do not touch the same place: (the choices, how many)."""
    c, taken = ch, []
    for x in good:
        if x[0] == "set" and any(y[0] == "set" and y[1] == x[1] and abs(int(y[2]) - int(x[2])) < 2 or y[0] == "not" and y[1] == x[1] and y[2] in x[3].split("+") for y in taken):
            continue
        taken.append(x); c = changed(c, x)
    return c, len(taken)


def changed(ch, idea):
    c = json.loads(json.dumps(ch))
    if idea[0] == "not":
        c["not_" + idea[1]].append(idea[2]); c["set_" + idea[1]] = {j: x for j, x in c["set_" + idea[1]].items() if idea[2] not in x.split("+")}
    else:
        c["set_" + idea[1]][str(idea[2])] = idea[3]
    return c


def tune(W, letters, facing, tries=24, jobs=1, extra=(), say=print, minutes=25.0, hold=False, never=None, hole=None, tell=lambda done, total: None, slice_min=0, began=None):
    """The best walk these drawings give, written to out/ with choices.json and report.json: (what the check says, report, score).
    tries: about so many builds; up to twice as many as long as the last three rounds still made the walk better.
    hold: the choices in choices.json were made by eye; they are the start even if the check likes the others better.
    never: {"not_fore": [...], "not_hind": [...]}: drawings somebody has ruled out by looking; no build uses them again.
    tell: called with (tries done, tries allowed) after every round.
    hole: part of the stride without a drawing that is too much to be mended by other choices: the walk is returned as it is.
    slice_min: Pause is raised in time for the call to end within so many minutes, counted from `began` (time.time()); call it again with the
    same files and it goes on.  One build is always made."""
    cp = os.path.join(W, "choices.json"); T = Tries(W, letters, facing, extra, slice_min, began); tell(0, tries)
    ch = dict(json.loads(json.dumps(EMPTY)), **(never or {})); best = T.build(ch, "out.try")
    if best[2]:
        T.keep(best, ch)
    if best[1]["faults"] or not best[2]:                  # drawings that were thought too far off may still give the better walk; the check decides
        ways = [dict(ch, max_rms=m, reach=q) for q in (1.0,) + SHORTER for m in (16, WIDER)][1:]; start = ch
        with cf.ThreadPoolExecutor(max(jobs, 1)) as ex:
            for k, (way, got) in enumerate(zip(ways, ex.map(lambda t: T.build(t[1], f"out.way{t[0]}"), enumerate(ways)))):
                if got[2] and got[0] < best[0]:
                    best, ch = got, way; T.keep(got, way)
                elif got[3]:
                    shutil.rmtree(got[3], ignore_errors=True)
                tell(0, tries)
        if ch != start:
            say(f"steps {ch['reach']:g} times as long as the widest drawings, drawings bent up to {ch['max_rms']} px: {best[0]:.2f}")
    old = dict(EMPTY, **json.load(open(cp))) if os.path.exists(cp) else ch
    if os.path.exists(cp) and old != ch:            # the choices of the last round, unless its drawings are gone or no longer fit
        again = T.build(old, "out.try")
        if again[2] and (hold or again[0] <= best[0]):
            best, ch = again, old; T.keep(again, old)
    if best[2] is None:
        raise RuntimeError(best[4])
    open_ = lambda b: b[1]["faults"] or b[1]["must_look"]
    if hole and best[1]["faults"] and max(best[2][w]["largest_gap"] for w in ("fore", "hind")) > hole:
        tries = 0
    say(f"start: {len(best[1]['faults'])} faults, {len(best[1]['must_look'])} to be looked at, score {best[0]:.2f}"); done, used, clean = set(), 0, 0; before = T.spent; last = 0
    while open_(best) and used < (2 * tries if used - last < 3 * max(jobs, 1) else tries) and (T.spent - before) / max(jobs, 1) < 60 * minutes and (best[1]["faults"] or clean < LOOK_TRIES):
        todo = [x for x in ideas(best[2], open_(best), ch) if key(changed(ch, x)) not in done][:max(jobs, 1)]
        if not todo:
            break
        ch_was = key(ch)
        with cf.ThreadPoolExecutor(max(jobs, 1)) as ex:
            got = list(ex.map(lambda t: T.build(changed(ch, t[1]), f"out.try{t[0]}"), enumerate(todo)))
        used += len(todo); clean += 0 if best[1]["faults"] else len(todo); done |= {key(changed(ch, x)) for x in todo}
        tell(min(used, 2 * tries), max(tries, min(used + 4, 2 * tries)))
        # nearly equal: the one that only puts something in a place, not the one that takes a drawing away for good.  It may be needed for the next fault
        k = min(range(len(got)), key=lambda k: (got[k][0] + (0.3 if todo[k][0] == "not" else 0.0)))
        if got[k][0] >= best[0] - 0.02:
            k = min(range(len(got)), key=lambda k: got[k][0])
        better = got[k][0] < best[0] - 0.02
        say(f"{used}: " + "; ".join(f"{' '.join(map(str, x))} {g[0]:.2f}" for x, g in zip(todo, got)) + (" -> kept" if better else ""))
        good = [todo[q] for q in sorted(range(len(got)), key=lambda q: got[q][0]) if got[q][0] < best[0] - 0.02]
        if len(good) > 1:                                # they mend different places as a rule: all of them at once
            c, m = together(ch, good)
            if m > 1:
                both = T.build(c, "out.both"); used += 1; say(f"    {m} of them together: {both[0]:.2f}")
                if both[2] and both[0] < got[k][0]:
                    best, ch, better = both, c, False; T.keep(best, ch)
                elif both[3]:
                    shutil.rmtree(both[3], ignore_errors=True)
        if better:
            best, ch = got[k], changed(ch, todo[k]); T.keep(best, ch)
        last = used if ch_was != key(ch) else last
        for g in got:
            if g[3]:
                shutil.rmtree(g[3], ignore_errors=True)
    out = os.path.join(W, "out"); new = T.frames(ch); shutil.rmtree(out, ignore_errors=True); os.rename(new, out)
    json.dump(ch, open(cp, "w"), indent=1); json.dump(best[2], open(os.path.join(W, "report.json"), "w"), indent=1)
    return best[1], best[2], best[0]


if __name__ == "__main__":
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("walk"); ap.add_argument("--letters", required=True); ap.add_argument("--facing", default="right", choices=["left", "right"])
    ap.add_argument("--tries", type=int, default=24); ap.add_argument("--jobs", type=int, default=1); ap.add_argument("--minutes", type=float, default=25.0); ap.add_argument("--slice", type=float, default=0)
    a = ap.parse_args()
    try:
        res, _, _ = tune(a.walk, a.letters, a.facing, a.tries, a.jobs, say=lambda t: print(t, flush=True), minutes=a.minutes, slice_min=a.slice)
    except Pause:
        print("not through yet, everything so far is kept: run the same command again"); sys.exit(2)
    for f in res["faults"] + res["must_look"]:
        print(f"  {'-' if f in res['faults'] else '?'} {f['check']}: {f['text']}\n      {f['why']}")
    sys.exit(1 if res["faults"] else 0)
