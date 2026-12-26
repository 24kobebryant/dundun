#!/usr/bin/env python3
"""Pretend to be the agent: walk a job folder through every state without generating anything, so the app can
be built and tested without waiting for (or paying for) real images.

  fake_agent.py <job> --pack READY_PACK_DIR [--speed 1.0] [--scene ok|missing|manual|rate-limit|no-tool|crash|unfit|bad-pack]

READY_PACK_DIR is a finished pet folder; it is copied and given the requested id and name.
ok          asks "does it look like your pet?", redraws on "no" (three rounds at most), finishes
manual      also asks for two images by hand and waits for them in inbox/
rate-limit  fails with rate_limited half way; run again and it goes on from there
no-tool     fails at once with no_image_tool
crash       exits in the middle without a word (what a closed terminal looks like); run again to go on
missing     finishes without a walk and without a roll, and without an independent review: the app has to tell the owner all three
unfit       the last check does not pass, so finish refuses and the job ends as failed with pack_invalid
bad-pack    finishes with a pack whose image is missing: the app has to refuse it and say so
"""
import argparse, atexit, json, os, shutil, subprocess, sys, tempfile, time

HERE = os.path.dirname(os.path.abspath(__file__))
ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
ap.add_argument("job"); ap.add_argument("--pack", required=True); ap.add_argument("--speed", type=float, default=1.0)
ap.add_argument("--scene", default="ok", choices=["ok", "missing", "manual", "rate-limit", "no-tool", "crash", "unfit", "bad-pack"])
a = ap.parse_args()
J = os.path.abspath(a.job)
# finish runs the check_pack.py next to job.py.  Here nothing was made, so nothing real can be checked: a copy of job.py
# gets a stand-in beside it.  Neither ever goes into the skill.
KIT = tempfile.mkdtemp(); atexit.register(shutil.rmtree, KIT, True); shutil.copy(os.path.join(HERE, "job.py"), KIT)
with open(os.path.join(KIT, "check_pack.py"), "w") as f:
    f.write("import sys\nok = %r\nprint('{\"deliver\": %%s}' %% str(ok).lower())\nsys.exit(0 if ok else 1)\n" % (a.scene != "unfit"))


def job(*args, ok=(0,)):
    p = subprocess.run([sys.executable, os.path.join(KIT, "job.py"), J] + list(args), capture_output=True, text=True)
    if p.returncode == 5:
        print("cancelled"); sys.exit(0)
    if p.returncode not in ok:
        sys.exit("job.py %s -> %d %s%s" % (args[0], p.returncode, p.stdout, p.stderr))
    return p


def status():
    return json.load(open(os.path.join(J, "status.json"), encoding="utf-8"))


def pause(s):
    time.sleep(s / a.speed)


def ask(*args):
    qid = args[0]
    if not os.path.exists(os.path.join(J, "answers", qid + ".json")) and (status().get("question") or {}).get("id") != qid:
        job("ask", *args)
    while True:
        p = job("wait", qid, "--timeout", "20", ok=(0, 4))
        if p.returncode == 0:
            return json.loads(p.stdout)


def mark(name):
    """True the first time only, so a second run goes on instead of failing again."""
    p = os.path.join(J, "work", "." + name)
    if os.path.exists(p):
        return False
    os.makedirs(os.path.dirname(p), exist_ok=True); open(p, "w").close()
    return True


req = json.load(open(os.path.join(J, "request.json"), encoding="utf-8"))
photos = [p["file"] for p in req["photos"]]
job("start", "--agent", "fake", "--images-from", "manual" if a.scene == "manual" else "agent")
state = lambda f: os.path.exists(os.path.join(J, "work", f))
if a.scene == "no-tool":
    job("fail", "no_image_tool", "-m", "没找到能画图的工具"); sys.exit(0)

os.makedirs(os.path.join(J, "review"), exist_ok=True)
if not state(".base-ok"):
    job("step", "check"); pause(2)
    for n in (1, 2, 3):
        qid = "likeness-%d" % n
        imgs = ["review/base-front-%d.jpg" % n, "review/base-side-%d.jpg" % n]
        if not os.path.exists(os.path.join(J, imgs[1])):
            job("step", "base", "-m", "正在画第 %d 版定妆照" % n)
            for f in imgs:
                job("image", os.path.basename(f)); pause(3)
                shutil.copy(os.path.join(J, photos[0]), os.path.join(J, f))
        ans = ask(qid, "--kind", "likeness", "--text", "这样画像不像%s？" % req["pet"]["name"], "--image", imgs[0], "--image", imgs[1],
                  *[x for p in photos for x in ("--compare", p)])
        if ans["choice"] == "yes":
            mark("base-ok"); break
    else:
        job("fail", "likeness_gave_up", "-m", "画了三版都不像，换几张更清楚的照片再试"); sys.exit(0)

if a.scene == "manual" and not state(".manual-ok"):
    need = []
    for n in ("wave8", "work8"):
        p = os.path.join(J, "work", "prompt_%s.txt" % n)
        open(p, "w", encoding="utf-8").write("(示例提示词 %s)" % n)
        need += ["--need", "%s=work/prompt_%s.txt,%s" % (n, n, photos[0])]
    ask("manual-1", "--kind", "images", "--text", "请用你常用的画图应用生成这 2 张图", "--option", "done=都放好了", *need)
    mark("manual-ok")

names = ["打招呼", "等你", "干活", "做完了", "出错了", "伸懒腰"]
done = status()["step"].get("sub", {}).get("done", 0) if status()["step"]["phase"] == "actions" else 0
for i in range(done, len(names)):
    job("step", "actions", "--done", str(i), "--total", str(len(names)), "-m", "正在画“%s”" % names[i])
    job("image", names[i]); pause(3)
    if i == 3 and a.scene == "rate-limit" and mark("limited"):
        job("fail", "rate_limited", "-m", "画图太频繁，被限流了，过几分钟点“继续”"); sys.exit(0)
    if i == 3 and a.scene == "crash" and mark("crashed"):
        os._exit(1)
for ph, s in (("walk", 4), ("build", 5), ("verify", 2)):
    job("step", ph); pause(s)

pid = req["pet"]["id"]; o = os.path.join(J, "out", pid)
shutil.rmtree(o, ignore_errors=True); shutil.copytree(a.pack, o)
pj = os.path.join(o, "pet.json"); m = json.load(open(pj, encoding="utf-8"))
m["id"], m["displayName"] = pid, req["pet"]["name"]
m["missing"] = []
if a.scene == "missing":
    gone = ("running-left", "running-right", "walk", "roll")
    m["rows"] = [r for r in m["rows"] if r["state"] not in gone]
    m["missing"] = [{"state": "walk", "why": "not_passed", "detail": "running-left: a paw on the ground slides (frames [3, 4])"},
                    {"state": "roll", "why": "not_drawn", "detail": "no grid"}]
json.dump(m, open(pj, "w", encoding="utf-8"), ensure_ascii=False, indent=1)
json.dump({"review": {"passed": True, "reviewer": "self" if a.scene == "missing" else "independent", "by": "fake", "found": []}},
          open(os.path.join(o, "quality.json"), "w"))
if a.scene == "bad-pack":
    f = next(r.get("sheet", m.get("spritesheetPath")) for r in m["rows"] if r["state"] == "idle")
    os.remove(os.path.join(o, f))
if a.scene == "unfit":
    job("finish", o, ok=(1,)); job("fail", "pack_invalid", "-m", "成品没过最后的检查，没有交给你"); sys.exit(0)
job("finish", o, *(["--missing", "walk=走起来脚会打滑，重画两次还是不行"] if a.scene == "missing" else []))
print("done", o)
