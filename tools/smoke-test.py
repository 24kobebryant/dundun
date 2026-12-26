#!/usr/bin/env python3
"""编好以后，把应用真的开起来查一遍：启动、宠物的画面、气泡、批准和拒绝、用照片做一只、退出再打开。

用法：python3 tools/smoke-test.py [build/CatPets.app] [--out <放图和日志的目录>] [--tools]

- 不需要 Claude Code 或 Codex，也不画图：干活的是 job-kit/fake_agent.py，成品是 samples/ 里的示例宠物改个名字。
- 都在一个临时目录里跑，窗口不上屏幕；不碰 ~/Library、~/.claude 和装好的那份蹲蹲。
- 只用系统自带的东西，一分钟左右。退出码 0 = 全过。
- --tools：连制作工具要用的组件也装一遍、跑一下，要下载约 430 MB，查完就删。
"""
import atexit, json, os, platform, shutil, subprocess, sys, tempfile, time, urllib.parse, zlib

REPO = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
args = [a for a in sys.argv[1:] if a != "--tools"]
OUT = os.path.abspath(args[args.index("--out") + 1]) if "--out" in args else None
if OUT: del args[args.index("--out"):args.index("--out") + 2]
APP = os.path.abspath(args[0] if args else os.path.join(REPO, "build", "CatPets.app"))
EXE, RES = os.path.join(APP, "Contents/MacOS/CatPets"), os.path.join(APP, "Contents/Resources")
HOOK = os.path.join(RES, "catpets-claude-hook")
KIT, SAMPLE = os.path.join(REPO, "job-kit"), os.path.join(REPO, "samples", "dami-chibi")
ROOT = tempfile.mkdtemp(prefix="dd ")        # 路径里故意带空格：平时用的 Application Support 也带
SOCK, LOG = os.path.join(ROOT, "run", "c.sock"), os.path.join(ROOT, "app.log")
SID, PET = "test-smoke", "dami-chibi"
SITE = "/Users/demo/shop-site"        # 只写在事件里，不用真有。不能用 ROOT：临时目录不算项目
failed = []
if OUT: os.makedirs(OUT, exist_ok=True)


def check(name, ok, detail=""):
    print(("通过 " if ok else "没过 ") + name + ("" if ok else "：" + str(detail)[:600]), flush=True)
    if not ok: failed.append(name)
    return ok


def run(*cmd):
    p = subprocess.run(cmd, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
    return p.returncode, p.stdout.decode("utf-8", "replace").strip()


def write(path, text, mode=0o644):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "w", encoding="utf-8") as f: f.write(text)
    os.chmod(path, mode)


class App:
    """一份隐藏的应用，东西都在 ROOT 里"""
    def __init__(self):
        self.env = dict(os.environ, CATPETS_DEBUG="1", CATPETS_DEBUG_HIDDEN="1", CATPETS_HEADLESS="1", CATPETS_ALLOW_MULTI="1", CATPETS_LAUNCH_DIRECT="1",
                        CATPETS_DIR=ROOT + "/pets", CATPETS_SOCK=SOCK, CATPETS_PREFS=ROOT + "/prefs.plist", CATPETS_CACHE=ROOT + "/cache",
                        CATPETS_HOOKS_SETTINGS=ROOT + "/claude/settings.json", CATPETS_HOOKS_SUPPORT=ROOT + "/hook support",
                        CATPETS_SKILL=ROOT + "/skill", CATPETS_TEST_AGENT=ROOT + "/agent.sh")
        self.p = None

    def start(self):
        t = time.time()
        with open(LOG, "ab") as log: self.p = subprocess.Popen([EXE], env=self.env, stdout=log, stderr=log)
        while time.time() - t < 60:
            if self.p.poll() is not None: return check("启动", False, "应用自己退出了，退出码 %s\n%s" % (self.p.returncode, tail(LOG)))
            if self.get("/debug/pets"): return check("启动，%.1f 秒后桌面上有宠物" % (time.time() - t), True)
            time.sleep(0.2)
        return check("启动", False, "60 秒了还没有宠物\n" + tail(LOG))

    def stop(self):
        if not self.p or self.p.poll() is not None: return
        self.p.terminate()
        try: self.p.wait(10)
        except subprocess.TimeoutExpired: self.p.kill(); self.p.wait()

    def quit(self):
        """和菜单里的“退出”走同一条路。返回退出码"""
        self.get("/debug/addpet/quit")
        try: return self.p.wait(20)
        except subprocess.TimeoutExpired: self.stop(); return "20 秒了还没退"

    def raw(self, path, /, **q):
        url = "http://dundun" + path + ("?" + urllib.parse.urlencode(q, quote_via=urllib.parse.quote) if q else "")
        return subprocess.run(["curl", "-s", "-m", "20", "--unix-socket", SOCK, url], stdout=subprocess.PIPE).stdout

    def get(self, path, /, **q):
        try: return json.loads(self.raw(path, **q))
        except ValueError: return None

    def pet(self, pid): return next((p for p in self.get("/debug/pets") or [] if p["pet"] == pid), {})

    def bubble(self):
        self.get("/debug/expand", pet=PET, on=1, mouse=0)
        time.sleep(0.8)
        return self.pet(PET).get("bubbleText", "")

    def job(self): return self.get("/debug/addpet/state") or {}

    def wait_job(self, what, good, limit=90):
        t, s = time.time(), {}
        while time.time() - t < limit:
            s = self.job()
            if good(s): return check(what, True) and s
            if s.get("phase") == "failed": break
            time.sleep(0.2)
        check(what, False, {k: s.get(k) for k in ("phase", "message", "error", "hint", "launchError", "importProblems")})
        return None


def tail(path, n=20):
    try:
        with open(path, encoding="utf-8", errors="replace") as f: return "".join(f.readlines()[-n:])
    except OSError: return ""


def hook(mode, event, **more):
    """照 Claude Code 的样子跑一次钩子程序"""
    p = subprocess.Popen([HOOK, mode], stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, env=dict(os.environ, CATPETS_SOCK=SOCK))
    p.stdin.write(json.dumps({"session_id": SID, "hook_event_name": event, "cwd": SITE, **more}).encode()); p.stdin.close(); p.stdin = None
    return p


def answer(p):
    out = p.communicate(timeout=20)[0].decode()
    return p.returncode, out.strip()


def drawn(png, name):
    """这张图里真的画了东西（空的图解开以后几乎只有 0）"""
    if OUT and png[:4] == b"\x89PNG":
        with open(os.path.join(OUT, name + ".png"), "wb") as f: f.write(png)
    if png[:8] != b"\x89PNG\r\n\x1a\n": return False
    i, data = 8, b""
    while i + 8 <= len(png):
        n = int.from_bytes(png[i:i + 4], "big")
        if png[i + 4:i + 8] == b"IDAT": data += png[i + 8:i + 8 + n]
        i += 12 + n
    raw = zlib.decompress(data)
    return len(set(raw)) > 100 and len(raw) - raw.count(0) > 20000


app = App()


@atexit.register
def clean():
    app.stop()
    if OUT and os.path.exists(LOG): shutil.copy(LOG, OUT)
    shutil.rmtree(ROOT, ignore_errors=True)


# ---- 编出来的东西 ----
arch = platform.machine()
print("这台机器：%s，macOS %s" % (arch, platform.mac_ver()[0]))
for f in (EXE, HOOK):
    got = run("lipo", "-archs", f)[1]
    check("%s 有这台机器用的那一半（%s）" % (os.path.basename(f), got), arch in got.split(), got)
code, text = run("codesign", "--verify", "--strict", "--deep", APP)
check("签名完整", code == 0, text)

# ---- 启动、画面 ----
os.makedirs(ROOT + "/run"); shutil.copytree(SAMPLE, ROOT + "/pets/" + PET)
write(ROOT + "/skill/scripts/setup.sh", 'mkdir -p "$2/bin"; ln -sf "%s" "$2/bin/python3"\n' % sys.executable)
shutil.copy(KIT + "/job.py", ROOT + "/skill/scripts/")
# 做出来的那只就是示例宠物，只在图里多塞一句看不见的话：素材一模一样的两只，应用再打开时只认一只
pack, note = ROOT + "/pack", b"tEXtComment\0smoke"; shutil.copytree(SAMPLE, pack)
with open(pack + "/idle.png", "r+b") as f:
    png = f.read(); f.seek(len(png) - 12)
    f.write((len(note) - 4).to_bytes(4, "big") + note + zlib.crc32(note).to_bytes(4, "big") + png[-12:])
write(ROOT + "/agent.sh", '#!/bin/sh\nexec "%s" "%s/fake_agent.py" "$PWD" --pack "%s" --speed 6\n' % (sys.executable, KIT, pack), 0o755)
if not app.start(): sys.exit(1)
print("屏幕：", json.dumps((app.get("/debug/screen") or {}).get("screens")))
check("示例宠物画出来了", drawn(app.raw("/debug/snapshot", pet=PET), "pet"))

# ---- 会话和气泡 ----
answer(hook("event", "SessionStart", source="startup"))
answer(hook("event", "UserPromptSubmit", prompt="购物车没用优惠券的时候会报错"))
answer(hook("event", "PreToolUse", tool_name="Edit", tool_input={"file_path": SITE + "/cart.js"}))
t = app.bubble()
check("气泡写着项目、任务和正在改的文件", all(w in t for w in ("shop-site", "购物车", "cart.js")), t)
ask = {"tool_name": "Bash", "tool_input": {"command": "rm dist/cart.old.js", "description": "删掉旧文件"}}
for press, want in (("allow", "allow"), ("deny", "deny")):
    p = hook("permission", "PermissionRequest", **ask)
    t = app.bubble()
    check("要批准：气泡里有完整的命令，没点之前钩子一直等着", "rm dist/cart.old.js" in t and p.poll() is None, t)
    app.get("/debug/decide", sid=SID, decision=press)
    code, text = answer(p)
    try: got = json.loads(text)["hookSpecificOutput"]["decision"]["behavior"]
    except (ValueError, KeyError): got = text
    check("点了以后，钩子回的是 " + want, (code, got) == (0, want), (code, text))
p = hook("permission", "PermissionRequest", **ask); app.bubble()
answer(hook("event", "Stop", last_assistant_message="修好了，空购物车也能结账。"))
check("没点就过去了：钩子什么都不说，退出码 0", answer(p) == (0, ""))
s = next((x for x in (app.get("/status") or {}).get("sessions", []) if x["session_id"] == SID), {})
check("做完了", s.get("state") in ("done", "finished"), s)
app.get("/debug/backdrop", style="light", x=200, y=100, w=520, h=330); app.get("/debug/place", pet=PET, x=460, y=140); time.sleep(0.6)
check("宠物和气泡画出来了", drawn(app.raw("/debug/render", scale=2), "bubble"))
app.get("/debug/backdrop", style="off")
answer(hook("event", "SessionEnd"))

# ---- 用照片做一只（假的 agent） ----
photos = [os.path.join(REPO, "style-examples", n) for n in ("realistic.png", "chibi.png")] + [SAMPLE + "/idle@2x.png"]
app.get("/debug/addpet/form", name="团团", species="cat", style="realistic", notes="")
app.get("/debug/addpet/photo", path="|".join(photos))
for i, view in enumerate(("front", "side", "tail")): app.get("/debug/addpet/tag", i=i, view=view)
app.get("/debug/addpet/goto", stage="preflight")
made = None
if app.wait_job("开始前的检查有结果", lambda s: (s.get("window") or {}).get("preflight") is not None):
    app.get("/debug/addpet/start", source="auto")
    if app.wait_job("问像不像", lambda s: s.get("phase") == "needsAnswer"):
        drawn(app.raw("/debug/addpet/render", fresh=1), "add-pet")
        app.get("/debug/addpet/choose", choice="yes")
        s = app.wait_job("做完，自动放进来", lambda s: s.get("imported"))
        made = next((p for p in (s or {}).get("onDesktop", []) if p != PET), None)
if check("新宠物在桌面上，画得出来", made and drawn(app.raw("/debug/snapshot", pet=made), "new-pet"), made):
    code = app.quit()
    check("正常退出，本地通道也收掉了", code == 0 and not os.path.exists(SOCK), code)
    check("应用没开时，钩子什么都不说，退出码 0", answer(hook("permission", "PermissionRequest", **ask)) == (0, ""))
    app.start()
    check("再打开，新宠物还在", app.pet(made) != {}, app.get("/debug/pets"))

# ---- 制作工具要用的组件 ----
if "--tools" in sys.argv:
    kit = ROOT + "/skill env"
    code, text = run("sh", REPO + "/pet-skill/scripts/setup.sh", "--env", kit)
    if check("组件装得上", code == 0, text):
        # 在示例宠物的两帧中间补一帧，再叫一声 ffmpeg
        test = """
import subprocess, sys; sys.path.insert(0, sys.argv[1]); from PIL import Image; import imageio_ffmpeg, interp
s = Image.open(sys.argv[2]).convert("RGBA"); m = interp.between(s.crop((0, 0, 384, 416)), s.crop((384, 0, 768, 416)), [0.5], tta=False)[0]
subprocess.run([imageio_ffmpeg.get_ffmpeg_exe(), "-version"], check=True, stdout=subprocess.DEVNULL); print(sum(v > 200 for v in m.getchannel("A").tobytes()))"""
        code, text = run("sh", "-c", '. "$1/env.sh"; export PETKIT_CACHE=; exec "$1/bin/python3" -B -c "$2" "$3" "$4"', "sh", kit, test, REPO + "/pet-skill/scripts/lib", SAMPLE + "/waving@2x.png")
        check("补帧和 ffmpeg 都能跑", code == 0 and text.isdigit() and int(text) > 5000, text)

print("全过了" if not failed else "没过 %d 项：%s" % (len(failed), "；".join(failed)))
sys.exit(1 if failed else 0)
