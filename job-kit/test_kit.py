#!/usr/bin/env python3
"""End-to-end test of the job kit in a temporary folder (path with spaces): every scene, checked by check_job.py
after every status change.  test_kit.py <ready pack>"""
import json, os, shutil, signal, subprocess, sys, tempfile, time
H = os.path.dirname(os.path.abspath(__file__)); PACK = os.path.abspath(sys.argv[1])
T = os.path.join(tempfile.mkdtemp(), "Application Support", "DunDun"); os.makedirs(T)
SK = os.path.join(T, "skill"); os.makedirs(SK + "/scripts")
shutil.copy(H + "/job.py", SK + "/scripts/job.py")
open(SK + "/scripts/setup.sh", "w").write('[ -e "$2/broken" ] && exit 3\nmkdir -p "$2/bin"; ln -sf "%s" "$2/bin/python3"\n' % sys.executable)


def new(name, maxi=20):
    J = os.path.join(T, "jobs", name); os.makedirs(J + "/photos")
    open(J + "/photos/1.jpg", "wb").write(b"x")
    json.dump({"format": 1, "job_id": name, "created_at": "2026-12-23T04:00:00Z", "kind": "new",
               "pet": {"id": "tuantuan-3f2a", "name": "团团", "species": "dog", "notes": ""}, "style": "chibi",
               "photos": [{"file": "photos/1.jpg", "view": "front"}], "images": {"source": "auto"},
               "limits": {"max_images": maxi}}, open(J + "/request.json", "w"), ensure_ascii=False)
    return J


def st(J):
    try: return json.load(open(J + "/status.json"))
    except FileNotFoundError: return {}


def check(J):
    p = subprocess.run([sys.executable, H + "/check_job.py", J], capture_output=True, text=True)
    assert p.returncode == 0, p.stdout


def answer(J, q, choice, text=""):
    os.makedirs(J + "/answers", exist_ok=True)
    json.dump({"format": 1, "question_id": q, "choice": choice, "text": text, "at": "2026-12-23T04:00:00Z"}, open(J + "/a.tmp", "w"))
    os.replace(J + "/a.tmp", "%s/answers/%s.json" % (J, q))


def run(J, scene, replies, kill=None):
    """Launch through launch.sh the way the app does, answering questions; returns (states seen, exit.json)."""
    ag = os.path.join(T, "agent.sh")
    open(ag, "w").write('#!/bin/sh\nexec "%s" "%s/fake_agent.py" "$PWD" --pack "%s" --speed 60 --scene %s\n' % (sys.executable, H, PACK, scene)); os.chmod(ag, 0o755)
    p = subprocess.Popen([H + "/launch.sh", J, SK, T + "/skill-env", "other", ag], stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, start_new_session=True)
    seen, seq = [], -1; end = time.time() + 60
    while p.poll() is None:
        assert time.time() < end, "stuck: %s" % st(J)
        s = st(J)
        if s and s["seq"] != seq:
            check(J); seq = s["seq"]
            if s["state"] not in seen[-1:]: seen.append(s["state"])
            q = s.get("question")
            if kill and s["state"] == kill:
                os.killpg(p.pid, signal.SIGKILL); p.wait(); return seen, None
            if q and q["id"] in replies: answer(J, q["id"], *replies[q["id"]])
        time.sleep(0.02)
    check(J); o = p.stdout.read(); ex = json.load(open(J + "/run/exit.json"))
    s = st(J)
    if s and s["state"] not in seen[-1:]: seen.append(s["state"])
    if ex["code"] and scene != "crash": print(o)
    return seen, ex


Y = {"likeness-1": ("yes",)}
J = new("ok"); print("ok", run(J, "ok", {"likeness-1": ("no", "脸太圆"), "likeness-2": ("yes",)}), st(J)["images"], st(J)["runs"]); assert st(J)["state"] == "done"
assert json.load(open(J + "/out/tuantuan-3f2a/pet.json"))["displayName"] == "团团"
r = st(J)["result"]; assert r["missing"] == [] and r["review"]["independent"] is True
J = new("missing"); print("missing", run(J, "missing", Y)); r = st(J)["result"]
assert [(x["state"], x["label"], x["text"]) for x in r["missing"]] == [("walk", "走路", "走起来脚会打滑，重画两次还是不行"), ("roll", "打滚", "这次没画")], r
assert r["review"]["independent"] is False and "没有独立复查" in r["review"]["text"]
J = new("unfit"); print("unfit", run(J, "unfit", Y)); assert st(J)["state"] == "failed" and st(J)["error"]["code"] == "pack_invalid"
J = new("manual"); print("manual", run(J, "manual", dict(Y, **{"manual-1": ("done",)}))); assert st(J)["state"] == "done"
J = new("limit"); print("rate-limit", run(J, "rate-limit", Y)); assert st(J)["error"]["code"] == "rate_limited"
used = st(J)["images"]["used"]; print(" again", run(J, "rate-limit", Y)); assert st(J)["state"] == "done" and st(J)["images"]["used"] > used and st(J)["runs"] == 2
J = new("notool"); run(J, "no-tool", {}); assert st(J)["error"]["code"] == "no_image_tool"
J = new("crash"); print("crash", run(J, "crash", Y)); assert st(J)["state"] == "running"; run(J, "crash", Y); assert st(J)["state"] == "done"
J = new("closed"); print("window closed at the question", run(J, "ok", {}, kill="needs_answer"))
pid = json.load(open(J + "/run/agent.json"))["pid"]; assert not os.path.exists(J + "/run/exit.json")
try: os.kill(pid, 0); raise SystemExit("agent still alive")
except ProcessLookupError: pass
answer(J, "likeness-1", "yes"); run(J, "ok", {}); assert st(J)["state"] == "done"   # answered while nobody listened
J = new("twice"); ag = T + "/slow.sh"; open(ag, "w").write("#!/bin/sh\nsleep 3\n"); os.chmod(ag, 0o755)
two = [H + "/launch.sh", J, SK, T + "/skill-env", "other", ag]; p1 = subprocess.Popen(two, stdout=subprocess.DEVNULL); time.sleep(1); before = open(J + "/run/agent.json").read()
for loc in ("C", "C.UTF-8", "en_US.UTF-8"):        # macOS sh reads a name straight on into a full-width bracket
    assert subprocess.run(two, capture_output=True, env=dict(os.environ, LC_ALL=loc)).returncode == 7, loc
assert open(J + "/run/agent.json").read() == before; p1.wait()
J = new("cancel"); open(J + "/cancel", "w").close(); os.makedirs(J + "/run"); run(J, "ok", {}); assert st(J)["state"] == "cancelled"
J = new("budget", 4); 
for i in range(5): rc = subprocess.run([sys.executable, H + "/job.py", J, "start" if i == 0 else "image"] + (["x"] if i else []), capture_output=True).returncode
assert rc == 0; assert subprocess.run([sys.executable, H + "/job.py", J, "image", "x"], capture_output=True).returncode == 6; check(J)
J = new("badpack"); run(J, "bad-pack", Y); assert st(J)["state"] == "done"
J = new("paste"); subprocess.run([H + "/launch.sh", J, SK, T + "/skill-env", "prepare"], check=True)
assert sorted(os.listdir(J + "/run")) == ["say.txt", "setup.log"] and subprocess.run([J + "/do", "job", "start"], capture_output=True).returncode == 0; check(J)
open(T + "/skill-env/broken", "w").close(); J = new("setup")
p = subprocess.run([H + "/launch.sh", J, SK, T + "/skill-env", "other", "/bin/true"], capture_output=True); assert json.load(open(J + "/run/exit.json"))["reason"] == "setup_failed"
DO = os.path.join(T, "jobs", "ok", "do")
open(SK + "/scripts/walk_tune.py", "w").write("print(1)\n")               # a real script that is not on the list
for bad in (["../evil"], ["walk_tune"], [""], [], ["job gen_image"], ["*"]):
    assert subprocess.run([DO] + bad, capture_output=True).returncode == 2, bad
# the real job.py: no check_pack.py beside it, or one that refuses, means no hand-over
J = os.path.join(T, "jobs", "missing"); s0 = json.load(open(J + "/status.json")); s0.update(state="running"); del s0["result"]; json.dump(s0, open(J + "/status.json", "w"))
fin = lambda *x: subprocess.run([J + "/do", "job", "finish", "out/tuantuan-3f2a", *x], capture_output=True, text=True)
assert fin().returncode == 2 and st(J)["state"] == "running"
open(SK + "/scripts/check_pack.py", "w").write("import sys; print('faults: x', sys.argv[2:]); sys.exit(1)\n")
p = fin(); assert p.returncode == 1 and "--final" in p.stdout and st(J)["state"] == "running" and "result" not in st(J); check(J)
open(SK + "/scripts/check_pack.py", "w").write("")
assert fin("--missing", "walk=paws slide").returncode == 2 and fin("--missing", "jumping=没画").returncode == 2 and st(J)["state"] == "running"
assert fin("--missing", "walk").returncode == 0 and st(J)["state"] == "done"; check(J)
# what the claude line hands over: every script by name, no wildcard for the folder
os.remove(T + "/skill-env/broken"); J = new("args"); ag = T + "/args.sh"; open(ag, "w").write('#!/bin/sh\nfor x in "$@"; do printf "%s\\n" "$x"; done > "$PWD/args.txt"\n'); os.chmod(ag, 0o755)
subprocess.run([H + "/launch.sh", J, SK, T + "/skill-env", "claude", ag], check=True); got = open(J + "/args.txt").read().split("\n")
assert "Bash(./do *)" not in got and "Bash(./do redraw *)" in got and "Agent(reviewer)" in got and json.loads(got[got.index("--agents") + 1])["reviewer"]["tools"]
assert "--permission-mode" not in got                     # this stand-in's --help does not name dontAsk, so the word is left out
open(ag, "w").write('#!/bin/sh\n[ "$1" = --help ] && { echo "dontAsk --ask-for-approval"; exit; }\nfor x in "$@"; do printf "%s\\n" "$x"; done > "$PWD/args.txt"\n')
for who in ("claude", "codex"):
    subprocess.run([H + "/launch.sh", J, SK, T + "/skill-env", who, ag], check=True, stdout=subprocess.DEVNULL); got = open(J + "/args.txt").read().split("\n")
    assert got[got.index({"claude": "--permission-mode", "codex": "-a"}[who]) + 1] == {"claude": "dontAsk", "codex": "never"}[who], got
# the skill's folder is only allowed to be read: as a second folder of the session claude would ask about it at every start
assert "--add-dir" not in got
for ver, names in (("2.0.76", None), ("2.1.101", {"UserPromptSubmit", "Stop", "StopFailure"}), ("2.1.358", {"UserPromptSubmit", "Stop", "StopFailure", "Interrupt"}), ("sh: not found", None)):
    open(ag, "w").write('#!/bin/sh\n[ "$1" = --help ] && { echo dontAsk; exit; }\n[ "$1" = --version ] && { echo "%s (Claude Code)"; exit; }\nfor x in "$@"; do printf "%%s\\n" "$x"; done > "$PWD/args.txt"\n' % ver)
    subprocess.run([H + "/launch.sh", J, SK, T + "/skill-env", "claude", ag], check=True, stdout=subprocess.DEVNULL); got = open(J + "/args.txt").read().split("\n")
    assert "--add-dir" not in got and "Read(/%s/**)" % os.path.realpath(SK) in [x.replace(SK, os.path.realpath(SK)) for x in got], got
    assert ("--settings" in got) == bool(names), (ver, got)
    if not names: continue
    hooks = json.loads(got[got.index("--settings") + 1])["hooks"]; assert set(hooks) == names, (ver, hooks)
# what the agent runs when a turn ends: claude hands the event over on stdin, codex as the last argument
TURN = J + "/run/turn.json"; say = '{"hook_event_name": "Stop", "last_assistant_message": "说完了 $HOME `x` \\"y\\""}'
def hook(e, text):
    p = subprocess.run(["sh", "-c", hooks[e][0]["hooks"][0]["command"]], input=text, text=True, capture_output=True, env=dict(os.environ, DUNDUN_RUN=J + "/run"))
    assert p.returncode == 0 and not p.stdout and not p.stderr, (e, p); return open(TURN).read()
for e in hooks: assert hook(e, say.replace("Stop", e)) == say.replace("Stop", e), e
quote = json.dumps({"hook_event_name": "Stop", "last_assistant_message": 'it said {"agent_id": "a1", "client": "x"}'}); assert hook("Stop", quote) == quote
for helper in ({"agent_id": "a1"}, {"session_id": "s", "agent_id": "a1", "agent_type": "reviewer"}):      # the reviewer stopping is not the agent stopping
    for sep in (None, (",", ":")): assert hook("StopFailure", json.dumps(dict(helper, hook_event_name="StopFailure", error="server_error"), separators=sep)) == quote
subprocess.run([H + "/launch.sh", J, SK, T + "/skill-env", "codex", ag], check=True, stdout=subprocess.DEVNULL); got = open(J + "/args.txt").read().split("\n")
assert not os.path.exists(TURN)                           # a new start forgets how the last one ended
note = got[got.index("-c") + 1]; assert note.startswith("notify=")
def told(**kw): subprocess.run(json.loads(note[7:]) + [json.dumps(dict({"type": "agent-turn-complete", "last-assistant-message": 'the "client": x'}, **kw), ensure_ascii=False, separators=(",", ":"))], check=True); return os.path.exists(TURN) and json.load(open(TURN))
assert not told(**{"input-messages": ["look at the pictures"]}) and not told(**{"input-messages": ["look", "Read it"]})      # a helper's turn
assert told(**{"input-messages": [open(J + "/run/say.txt").read().strip()]})["type"] == "agent-turn-complete"           # ours, also without client
assert told(client="codex-tui", **{"input-messages": ["继续 $HOME `x`"]})["input-messages"] == ["继续 $HOME `x`"]
assert told(**{"input-messages": ["look at the pictures"]})["input-messages"] == ["继续 $HOME `x`"]
assert not [f for f in os.listdir(J + "/run") if f.startswith("turn.") and f != "turn.json"]
away = T + "/away"; os.mkdir(away)                        # a link to a folder: not moved into it, and nothing at all when run itself is one
for tell in (lambda: hook("Stop", say), lambda: told(client="codex-tui")):
    os.remove(TURN); os.symlink(away, TURN); tell(); assert os.path.isfile(TURN) and not os.path.islink(TURN) and not os.listdir(away)
os.rename(J + "/run", T + "/elsewhere"); os.symlink(away, J + "/run"); assert not told(client="codex-tui") and not os.listdir(away)
p = subprocess.run(["sh", "-c", hooks["Stop"][0]["hooks"][0]["command"]], input=say, text=True, capture_output=True, env=dict(os.environ, DUNDUN_RUN=J + "/run")); assert (p.returncode, p.stdout, p.stderr, os.listdir(away)) == (0, "", "", [])
os.remove(J + "/run"); os.rename(T + "/elsewhere", J + "/run")
# ./do says when it was last used and as which process
p = subprocess.Popen([J + "/do", "job", "show"], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL); p.wait(); assert open(J + "/run/do.at").read() == "%d job\n" % p.pid
# the agent can leave links in its folder: nothing that launch.sh writes goes through them
J = new("links"); os.makedirs(J + "/run"); mine = T + "/mine"; open(mine, "w").write("mine")
for f in ("run/exit.json.tmp", "run/agent.json.tmp", "run/setup.log", "run/say.txt", "do.tmp"): os.symlink(mine, os.path.join(J, f))
for f in ("do", "run/agent.json"): os.symlink(away, os.path.join(J, f))
open(ag, "w").write('#!/bin/sh\nln -s "%s" run/exit.json.tmp; ln -s "%s" run/exit.json\n' % (mine, away)); go = [H + "/launch.sh", J, SK, T + "/skill-env", "other", ag]
subprocess.run(go, check=True, stdout=subprocess.DEVNULL); assert open(mine).read() == "mine" and not os.listdir(away) and json.load(open(J + "/run/exit.json"))["reason"] == "agent_ended"
assert not os.path.islink(J + "/do") and "scripts" in open(J + "/do").read() and open(J + "/run/say.txt").read().startswith("Read ")
os.rename(J + "/run", T + "/run"); os.symlink(T + "/run", J + "/run"); assert subprocess.run(go, capture_output=True).returncode == 2
os.remove(J + "/run"); os.mkdir(J + "/run"); open(ag, "w").write('#!/bin/sh\nmv run r2; ln -s "%s" run\n' % away); subprocess.run(go, check=True, stdout=subprocess.DEVNULL); assert not os.listdir(away)
print("all good")
