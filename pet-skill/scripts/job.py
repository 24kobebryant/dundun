#!/usr/bin/env python3
"""Talk to the desktop-pet app through a job folder.  Standard library only (Python 3.9+).

  job.py <job> show                                   what the app asked for, what is answered, what is next
  job.py <job> start [--agent NAME] [--images-from S] first call of every run (also when resuming)
  job.py <job> step PHASE [--done N --total N] [-m "one sentence for the person"]
  job.py <job> image LABEL                            BEFORE every image generation, failed ones included
  job.py <job> ask ID --kind K --text T [--option id=label[:text]]... [--image F]... [--compare F]... [--need NAME=PROMPTFILE[,REF...]]...
  job.py <job> wait [ID] [--timeout 110]              wait for the answer to the open question
  job.py <job> fail CODE -m "one sentence for the person" [--detail TEXT] [--final]
  job.py <job> finish PACK_DIR [--missing 'ACTION=why, in Chinese, for the owner[|more about the same reason]']... [--preview F]... [--note T]...
                                                      runs check_pack.py --final itself and hands over only what passes;
                                                      what is missing and who reviewed it are read from the pack

Exit codes: 0 ok, 1 finish: the pack may not be handed over yet, 2 wrong use, 4 no answer yet (run wait again), 5 the person cancelled (stop now, write
nothing more), 6 the image budget is used up (ask or fail, do not generate).
The format is described in JOB-FORMAT.md.
"""
import argparse, datetime, json, os, re, subprocess, sys, time

FORMAT = 1
PHASES = [("check", "检查照片和工具"), ("base", "画定妆照"), ("likeness", "等你确认像不像"),
          ("actions", "画动作"), ("walk", "画走路"), ("build", "补帧和打包"), ("verify", "最后检查")]
CODES = {"no_image_tool", "not_logged_in", "rate_limited", "quota_used_up", "image_refused", "budget_reached",
         "photos_unusable", "likeness_gave_up", "tools_missing", "pack_invalid", "internal"}
# What the owner reads about an action the pet does not have.  The pack's pet.json says which and why ("missing").
# The names are the ones the app shows in its list of actions.
LABELS = {"idle": "待机", "waiting": "等你", "running": "干活", "review": "看一看", "waving": "打招呼", "failed": "出错了", "jumping": "做完了",
          "stretch": "伸懒腰", "roll": "打滚", "lick": "舔毛", "pant": "喘气", "turn": "转身", "walk": "走路"}
WHY = {"not_drawn": "这次没画", "not_passed": "画了，但没过检查，就没放进来", "build_failed": "图画好了，拼成动画时没成功",
       "not_supported": "这种画风现在还做不了"}


def now():
    return datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def read(p, default=None):
    try:
        with open(p, encoding="utf-8") as f:
            return json.load(f)
    except FileNotFoundError:
        return default


def write(p, data):
    """Whole file or nothing: the app may read at any moment."""
    os.makedirs(os.path.dirname(p), exist_ok=True)
    tmp = "%s.tmp-%d" % (p, os.getpid())
    with open(tmp, "w", encoding="utf-8") as f:
        json.dump(data, f, ensure_ascii=False, indent=1)
        f.write("\n")
    os.replace(tmp, p)


class Job:
    def __init__(self, d):
        self.d = os.path.abspath(d)
        self.req = read(self.p("request.json"))
        if not self.req:
            die(2, "no request.json in " + self.d)
        if self.req.get("format") != FORMAT:
            die(2, "request.json is format %r, this script knows %d" % (self.req.get("format"), FORMAT))
        self.st = read(self.p("status.json")) or {}

    def p(self, *a):
        return os.path.join(self.d, *a)

    def inside(self, f):
        """Paths in the files are relative to the job folder and never leave it."""
        full = os.path.realpath(f if os.path.isabs(f) else self.p(f))
        root = os.path.realpath(self.d)
        if not full.startswith(root + os.sep):
            die(2, f + " is outside the job folder")
        if not os.path.exists(full):
            die(2, f + " does not exist")
        return os.path.relpath(full, root)

    def save(self, **kw):
        self.st.update(kw)
        self.st["seq"] = self.st.get("seq", 0) + 1
        self.st["updated_at"] = now()
        write(self.p("status.json"), self.st)

    def fresh(self):
        return {"format": FORMAT, "job_id": self.req["job_id"], "started_at": now(), "runs": 0, "last_answer": None,
                "images": {"used": 0, "max": self.req["limits"]["max_images"]},
                "step": {"phase": PHASES[0][0], "index": 1, "total": len(PHASES), "title": PHASES[0][1]}}

    def cancelled(self):
        if os.path.exists(self.p("cancel")):
            if self.st.get("state") != "cancelled":
                for k, v in self.fresh().items():
                    self.st.setdefault(k, v)
                self.save(state="cancelled", message="已取消", question=None, error=None)
            die(5, "cancelled by the person: stop now")

    def answer(self, qid):
        return read(self.p("answers", qid + ".json"))


def die(code, msg):
    print(msg, file=sys.stderr if code == 2 else sys.stdout)
    sys.exit(code)


def out(d):
    print(json.dumps(d, ensure_ascii=False, indent=1))


def cmd_show(j, a):
    answers = {}
    ad = j.p("answers")
    for f in sorted(os.listdir(ad)) if os.path.isdir(ad) else []:
        if f.endswith(".json"):
            answers[f[:-5]] = read(os.path.join(ad, f))
    out({"request": j.req, "status": j.st, "answers": answers})


def cmd_start(j, a):
    s = j.st
    if s.get("state") == "done":
        die(0, "already done: " + s["result"]["pack"])
    base = dict(j.fresh(), **{k: s[k] for k in ("started_at", "images", "step") if s.get(k)})
    base["last_answer"] = s.get("last_answer")
    base["runs"] = s.get("runs", 0) + 1
    if a.agent:
        base["agent"] = a.agent
    if a.images_from:
        base["images_from"] = a.images_from
    q = s.get("question")
    if q and not j.answer(q["id"]):
        j.save(**base)          # a question is still open: keep it on the person's screen
        out({"next": "wait", "question": q["id"], "resumed": base["runs"] > 1})
        return
    if q:
        base["last_answer"] = q["id"]
    j.save(state="running", error=None, question=None, message=s.get("message") if base["runs"] > 1 else "开始了", **base)
    out({"next": "go on", "phase": j.st["step"]["phase"], "resumed": base["runs"] > 1,
         "answered": {"id": q["id"], "answer": j.answer(q["id"])} if q else None})


def cmd_step(j, a):
    names = [p for p, _ in PHASES]
    if a.phase not in names:
        die(2, "phase must be one of " + ", ".join(names))
    i = names.index(a.phase)
    step = {"phase": a.phase, "index": i + 1, "total": len(PHASES), "title": PHASES[i][1]}
    if a.total:
        step["sub"] = {"done": a.done or 0, "total": a.total}
    j.save(state="running", step=step, message=a.message or PHASES[i][1], question=None, error=None)


def cmd_image(j, a):
    im = j.st.get("images") or die(2, "run start first")
    if im["used"] >= im["max"]:
        die(6, "image budget used up (%d of %d)" % (im["used"], im["max"]))
    im["used"] += 1
    log = j.st.setdefault("image_log", [])
    log.append({"n": im["used"], "label": a.label, "at": now()})
    j.save(images=im)
    print("image %d of at most %d" % (im["used"], im["max"]))


def cmd_ask(j, a):
    if j.answer(a.id):
        die(2, "question id %s was already used; take a new one" % a.id)
    opts = []
    for o in a.option or ["yes=像", "no=不像:text"]:
        oid, _, label = o.partition("=")
        needs = label.endswith(":text")
        opts.append({"id": oid, "label": label[:-5] if needs else label, "text": needs})
    q = {"id": a.id, "kind": a.kind, "text": a.text, "options": opts, "asked_at": now()}
    if a.image:
        q["images"] = [j.inside(f) for f in a.image]
    if a.compare:
        q["compare"] = [j.inside(f) for f in a.compare]
    if a.need:
        q["needs"] = []
        for n in a.need:
            name, _, rest = n.partition("=")
            files = rest.split(",")
            q["needs"].append({"name": name, "prompt": j.inside(files[0]), "refs": [j.inside(r) for r in files[1:]],
                               "save_as": "inbox/%s.png" % name})
        os.makedirs(j.p("inbox"), exist_ok=True)
    j.save(state="needs_answer", question=q, message=a.text, error=None)
    print("asked; now run: job.py <job> wait " + a.id)


def cmd_wait(j, a):
    qid = a.id or (j.st.get("question") or {}).get("id") or die(2, "no open question")
    lp = j.p("run", "listener.json")
    end = time.time() + a.timeout
    try:
        while True:
            write(lp, {"pid": os.getpid(), "question": qid, "at": now()})
            j.cancelled()
            ans = j.answer(qid)
            if ans:
                j.st = read(j.p("status.json"))
                if (j.st.get("question") or {}).get("id") == qid:
                    j.save(state="running", question=None, last_answer=qid, message="收到，继续做")
                out(ans)
                return
            if time.time() >= end:
                print("no answer yet: run the same command again; the question stays open if you have to stop")
                sys.exit(4)
            time.sleep(min(2, max(0.05, end - time.time())))
    finally:
        if os.path.exists(lp):
            os.remove(lp)


def cmd_fail(j, a):
    if a.code not in CODES:
        die(2, "code must be one of " + ", ".join(sorted(CODES)))
    if a.code == "likeness_gave_up":                   # only the owner can say that it does not look like the pet, and three times
        ad = j.p("answers")
        no = sum((read(os.path.join(ad, f)) or {}).get("choice") == "no" for f in (os.listdir(ad) if os.path.isdir(ad) else []) if re.match(r"likeness.*\.json$", f))
        if no - j.st.get("gave_up_after", 0) < 3:
            die(2, "likeness_gave_up is for three answers \"no\" from the person; there are %d. A picture you are not content with "
                   "is no failure: put the best one you have in place (redraw.py --use) and ask" % (no - j.st.get("gave_up_after", 0)))
        j.st["gave_up_after"] = no                     # started again after this: three new rounds
    j.save(state="failed", question=None, message=a.message,
           error={"code": a.code, "message": a.message, "detail": a.detail or "", "retryable": not a.final})


def told(m, given):
    """The pack's own list of missing actions, each with a sentence for the owner."""
    own = {}
    for g in given or []:
        st, _, text = g.partition("=")
        own[st.strip()] = [t.strip() for t in (text + "|").split("|")[:2]]
    have = [x.get("state") for x in m.get("missing", [])]
    for st, (text, more) in own.items():
        if st not in have:
            die(2, "--missing %s: the pack's pet.json does not list it under \"missing\"" % st)
        if text and not re.search("[\u4e00-\u9fff]", text):
            die(2, "--missing %s: the reason is for the owner, write it in Chinese" % st)
        if more and not re.search("[\u4e00-\u9fff]", more):
            die(2, "--missing %s: the owner can open the part after \"|\" too, write it in Chinese" % st)
    res = []
    for x in m.get("missing", []):
        st, why = x.get("state"), x.get("why")
        text, more = own.get(st) or ("", "")
        # "detail" is shown to the owner as it stands.  What the program wrote into the pack is for the agent (English, numbers, maybe
        # another reason than the one given here), so it stays in the pack.
        res.append({"state": st, "label": LABELS.get(st, st), "why": why if why in WHY else "build_failed",
                    "text": text or WHY.get(why, WHY["build_failed"]), "detail": more})
    return res


def cmd_finish(j, a):
    pack = j.inside(a.pack)
    m = read(j.p(pack, "pet.json"))
    if not m:
        die(2, "no pet.json in " + pack)
    if m.get("id") != j.req["pet"]["id"]:
        die(2, "pet.json id is %r, the request says %r" % (m.get("id"), j.req["pet"]["id"]))
    states = [r.get("state") for r in m.get("rows", [])]
    if "idle" not in states:
        die(2, "the pack has no idle row")
    missing = told(m, a.missing)
    previews = [j.inside(f) for f in a.preview or []]
    # Nothing goes to the owner that check_pack.py --final does not let through: errors, faults, a walk that fails, no review
    chk = os.path.join(os.path.dirname(os.path.abspath(__file__)), "check_pack.py")
    if not os.path.exists(chk):
        die(2, "check_pack.py is not next to job.py: the pack cannot be checked, so it cannot be handed over")
    p = subprocess.run([sys.executable, "-B", chk, j.p(pack), "--final"], capture_output=True, text=True)
    j.st = read(j.p("status.json")) or j.st
    j.cancelled()                                      # the check takes a while
    if p.returncode != 0:
        j.save(state="running", message="最后检查没过，正在处理", question=None, error=None)
        print((p.stdout + p.stderr[-2000:]).strip())
        die(1, "not handed over: check_pack.py --final did not pass.  Mend what it names, or leave that action out and build again, "
               "or have the pack reviewed (scripts/review.py); if it stays so: job.py <job> fail pack_invalid")
    rev = (read(j.p(pack, "quality.json")) or {}).get("review") or {}
    alone = rev.get("reviewer") != "independent"
    j.save(state="done", question=None, error=None, message="%s做好了" % j.req["pet"]["name"],
           step={"phase": PHASES[-1][0], "index": len(PHASES), "total": len(PHASES), "title": "完成"},
           finished_at=now(),
           result={"pack": pack, "states": states, "missing": missing, "notes": a.note or [], "previews": previews,
                   "review": {"independent": not alone, "by": rev.get("by") or "",
                              "text": "没有独立复查，只有做它的 agent 自己看过" if alone else "另一个没参与制作的 agent 复查过"}})
    print("handed over")


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("job")
    sp = ap.add_subparsers(dest="cmd", required=True)
    sp.add_parser("show")
    c = sp.add_parser("start"); c.add_argument("--agent"); c.add_argument("--images-from")
    c = sp.add_parser("step"); c.add_argument("phase"); c.add_argument("--done", type=int); c.add_argument("--total", type=int); c.add_argument("-m", "--message")
    c = sp.add_parser("image"); c.add_argument("label")
    c = sp.add_parser("ask"); c.add_argument("id"); c.add_argument("--kind", default="choice", choices=["likeness", "choice", "images"])
    c.add_argument("--text", required=True)
    for f in ("option", "image", "compare", "need"):
        c.add_argument("--" + f, action="append")
    c = sp.add_parser("wait"); c.add_argument("id", nargs="?"); c.add_argument("--timeout", type=float, default=110)
    c = sp.add_parser("fail"); c.add_argument("code"); c.add_argument("-m", "--message", required=True); c.add_argument("--detail"); c.add_argument("--final", action="store_true")
    c = sp.add_parser("finish"); c.add_argument("pack")
    for f in ("missing", "preview", "note"):
        c.add_argument("--" + f, action="append")
    a = ap.parse_args()
    j = Job(a.job)
    if a.cmd != "show":
        j.cancelled()
        if a.cmd != "start" and not j.st:
            die(2, "run start first")
    globals()["cmd_" + a.cmd](j, a)


def report(phase, done, total, text):
    """For the long scripts (build, walk_step): in a job folder the app's window shows how far they are.  They stop here when the owner has cancelled."""
    if not os.path.exists("request.json"):
        return
    r = subprocess.run([sys.executable, "-B", os.path.abspath(__file__), ".", "step", phase, "--done", str(done), "--total", str(total), "-m", text],
                       capture_output=True, text=True)
    if r.returncode == 5:
        print("cancelled by the owner"); sys.exit(5)


if __name__ == "__main__":
    main()
