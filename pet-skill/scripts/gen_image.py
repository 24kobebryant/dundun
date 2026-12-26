#!/usr/bin/env python3
"""Make one image with whatever this machine has, or take in one the person made by hand.

  gen_image.py --prompt prompt.txt --out work/grids/wave8.png [--provider P] [--size 1536x1024] ref1.png ref2.jpg ...
  gen_image.py --which                       which provider would be used, and is it ready
  gen_image.py --take inbox/wave8.png --out work/grids/wave8.png     bring in an image made elsewhere (also a plain copy)

Provider: --provider, else request.json's images.source (job folder mode), else ./pet-config.json, else auto.
  auto    codex if it is installed and logged in, else the service in pet-config.json, else manual
  codex   the Codex command on this machine, with the person's own login. No key needed.
  openai  {"provider": "openai", "model": "<image model id>", "api_key_env": "OPENAI_API_KEY"} in pet-config.json
  gemini  {"provider": "gemini", "model": "<image model id>", "api_key_env": "GEMINI_API_KEY"}
  manual  writes <out>.request/ (prompt.txt, references in order, README.txt) and exits with code 3
Keys are read from the named environment variable, never written or printed. Only the prompt and the references you
pass are sent, and only to the chosen service. Calls are kept --gap seconds apart (default 40).

An agent that has its own image tool uses that tool, not this script.
In a job folder (request.json here) this script counts the image itself: do NOT run `job image` before it.
One image takes one to three minutes, up to 10: give the command a time limit of 10 minutes.

Exit codes: 0 saved, 2 wrong use, 3 manual request written, 5 the person cancelled, 6 image budget used up,
10 rate limited (wait some minutes), 11 not logged in or no key, 12 refused, 13 this provider is not on this
machine, 14 no image came back (try once more), 15 quota used up.

codex:  used for about 70 images on one Mac.
openai: POST /v1/images/edits (multipart, image[] per reference, background=transparent), at most 16 references. NOT TESTED live.
gemini: generateContent with inline_data, at most 14 references; no transparent background, so the prompt asks for
        plain #00FF00 and the script keys it out (rougher edges). NOT TESTED live.
"""
import argparse, base64, json, mimetypes, os, re, shutil, subprocess, sys, tempfile, time, urllib.error, urllib.request, uuid

HERE = os.path.dirname(os.path.abspath(__file__))
ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
ap.add_argument("--prompt"); ap.add_argument("--out"); ap.add_argument("--take"); ap.add_argument("--which", action="store_true")
ap.add_argument("--provider", choices=["auto", "codex", "openai", "gemini", "manual"])
ap.add_argument("--config", default="pet-config.json"); ap.add_argument("--size", default="auto")
ap.add_argument("--gap", type=int, default=40); ap.add_argument("refs", nargs="*")
a = ap.parse_args()


def stop(code, msg):
    print(msg, file=sys.stderr); sys.exit(code)


def check_cancel():
    """Job folder mode: stop with 5 as soon as the person has cancelled.  job.py writes the state down; it looks
    for the cancel file before anything else, so this counts no image."""
    if os.path.exists("request.json") and os.path.exists("cancel"):
        subprocess.run([sys.executable, "-B", os.path.join(HERE, "job.py"), ".", "image", "cancelled"], capture_output=True)
        stop(5, "cancelled by the person: stop now")


def wait(seconds):
    end = time.time() + seconds
    while time.time() < end:
        check_cancel(); time.sleep(min(2, max(0, end - time.time())))
    check_cancel()


def find_codex():
    """The command on PATH, or the one that comes inside the ChatGPT / Codex app."""
    c = [os.environ.get("CODEX_BIN"), shutil.which("codex")]
    for root in ("/Applications", os.path.expanduser("~/Applications")):
        c += [os.path.join(root, "ChatGPT.app/Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex"),
              os.path.join(root, "ChatGPT.app/Contents/Resources/codex"), os.path.join(root, "Codex.app/Contents/Resources/codex")]
    return next((x for x in c if x and os.access(x, os.X_OK)), None)


def codex_ready(b):
    try:
        r = subprocess.run([b, "login", "status"], capture_output=True, text=True, timeout=30, stdin=subprocess.DEVNULL)
        return r.returncode == 0 and "not logged in" not in (r.stdout + r.stderr).lower()
    except (OSError, subprocess.TimeoutExpired):
        return False


def green_to_alpha(raw, dst):
    import numpy as np
    from PIL import Image
    im = np.asarray(Image.open(raw).convert("RGB")).astype(np.int16)
    r, g, bl = im[..., 0], im[..., 1], im[..., 2]
    green = g - np.maximum(r, bl)                      # how much greener than anything else
    alpha = np.clip(255 - (green - 40) * 4, 0, 255).astype(np.uint8)
    rgb = im.copy(); spill = alpha < 255
    rgb[..., 1][spill] = np.minimum(g, np.maximum(r, bl))[spill]   # take the green spill off the edge
    Image.fromarray(np.dstack([rgb.astype(np.uint8), alpha]), "RGBA").save(dst)


check_cancel()
if a.take:
    if not a.out:
        stop(2, "--take needs --out")
    if not os.path.exists(a.take):
        stop(2, a.take + " does not exist")
    os.makedirs(os.path.dirname(os.path.abspath(a.out)), exist_ok=True)
    import numpy as np
    from PIL import Image
    im = Image.open(a.take); arr = np.asarray(im.convert("RGBA")).astype(np.int16)
    edge = np.concatenate([arr[0], arr[-1], arr[:, 0], arr[:, -1]])
    if (edge[:, 3] < 16).mean() > 0.7:
        im.convert("RGBA").save(a.out)
    elif (edge[:, 1] - np.maximum(edge[:, 0], edge[:, 2]) > 90).mean() > 0.7:
        green_to_alpha(a.take, a.out); print("green background removed")
    else:
        stop(14, "the background is neither transparent nor plain green: ask for the image again with one of the two")
    print("saved", a.out); sys.exit()

job = json.load(open("request.json", encoding="utf-8")) if os.path.exists("request.json") else None
cfg = json.load(open(a.config, encoding="utf-8")) if os.path.exists(a.config) else {}
if job:
    ji = job.get("images", {})
    cfg.update({k: ji[k] for k in ("model", "api_key_env") if ji.get(k)})
prov = a.provider or (job or {}).get("images", {}).get("source") or cfg.get("provider") or "auto"
if prov == "agent":
    if a.which:
        print("agent: use your own image tool"); sys.exit()
    stop(2, "the person chose the agent's own image tool (images.source = agent): use that, not this script")
codex = find_codex()
if prov == "auto":
    if codex and codex_ready(codex):
        prov = "codex"
    elif cfg.get("provider") in ("openai", "gemini") and os.environ.get(cfg.get("api_key_env", ""), ""):
        prov = cfg["provider"]
    else:
        prov = "manual"
elif prov == "codex":
    if not codex:
        stop(13, "no codex command on this machine")
    if not codex_ready(codex):
        stop(11, "codex is not logged in: run `codex login`, or open the ChatGPT app and sign in")
if a.which:
    print(prov); sys.exit()
if not (a.prompt and a.out):
    stop(2, "--prompt and --out are needed")
prompt = open(a.prompt, encoding="utf-8").read().strip()
if os.path.exists(a.out):
    stop(2, f"{a.out} exists; not overwriting")
for r in a.refs:
    if not os.path.exists(r):
        stop(2, f"reference {r} does not exist")
outdir = os.path.dirname(os.path.abspath(a.out)); os.makedirs(outdir, exist_ok=True)
label = os.path.splitext(os.path.basename(a.out))[0]

if prov == "manual":
    d = a.out + ".request"; os.makedirs(d, exist_ok=True)
    with open(os.path.join(d, "prompt.txt"), "w", encoding="utf-8") as f:
        f.write(prompt + "\n\nIf you cannot make a transparent background: use one flat pure green (#00FF00) everywhere "
                "outside the animal, no gradient, no shadow, no green on the animal.\n")
    names = []
    for i, r in enumerate(a.refs, 1):
        names.append(os.path.join(d, f"image{i}{os.path.splitext(r)[1]}")); shutil.copy(r, names[-1])
    with open(os.path.join(d, "README.txt"), "w", encoding="utf-8") as f:
        f.write("Open any chat app that can make images. Attach image1, image2, ... in this order, paste prompt.txt,\n"
                "ask for a transparent background (PNG), and save the result as:\n  " + os.path.abspath(a.out) + "\n")
    print("manual request written to", d)
    if job:
        print(f"for `job ask --kind images`:  --need '{label}=" + ",".join([os.path.join(d, "prompt.txt")] + names) + "'")
        print(f"after the answer:  gen_image --take inbox/{label}.png --out {a.out}")
    sys.exit(3)


def count():
    """Job folder mode: one image off the budget, before anything is sent."""
    if job:
        r = subprocess.run([sys.executable, "-B", os.path.join(HERE, "job.py"), ".", "image", label], capture_output=True, text=True)
        if r.returncode:
            stop(r.returncode, (r.stdout + r.stderr).strip())
        print(r.stdout.strip(), flush=True)


stamp = os.path.join(tempfile.gettempdir(), "photo-to-pet-last-image")     # shared: two jobs use one login


def pace():
    if os.path.exists(stamp):
        wait(min(a.gap, max(0, a.gap - (time.time() - os.path.getmtime(stamp)))))
    with open(stamp, "w"):
        pass


def codex_failure(log, err, last):
    """(exit code, words) for a run that left no image.  Only error events, stderr and the closing words count:
    the prompt is echoed in the log and may contain any word."""
    ev = [l for l in log.splitlines() if re.search(r'"type": ?"(error|turn\.failed)"', l)]
    text = "\n".join(ev + [err, last]).strip(); low = text.lower()
    for code, pat in ((15, r"usage limit|quota|out of credits|limit reached"), (10, r"\b429\b|rate.?limit|too many requests"),
                      (11, r"\b401\b|not logged in|log ?in again|unauthorized"), (12, r"content policy|safety system|moderation|refus")):
        if re.search(pat, low):
            return code, text[-600:]
    return 14, text[-600:]


def run_codex(cmd, d, text):
    """Output and errors of one run; ends it after 4 minutes, or at once when the person cancels."""
    p = subprocess.Popen(cmd, cwd=d, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
    end = time.time() + 240; send = text
    try:
        while True:
            try:
                return p.communicate(send, timeout=2)
            except subprocess.TimeoutExpired:
                send = None; check_cancel()
                if time.time() > end:
                    stop(14, "codex did not finish within 4 minutes")
    finally:
        if p.poll() is None:
            p.terminate()
            try:
                p.wait(10)
            except subprocess.TimeoutExpired:
                p.kill()


def with_codex():
    # Codex works in its own folder: it sees copies of the references and nothing else to pick up.
    d = tempfile.mkdtemp(prefix=".codex-", dir=outdir)
    try:
        cmd = [codex, "exec", "--skip-git-repo-check", "-s", "workspace-write", "-c", "model_reasoning_effort=low"]
        for i, r in enumerate(a.refs, 1):
            f = os.path.join(d, f"image{i}{os.path.splitext(r)[1].lower()}"); shutil.copy(r, f); cmd += ["-i", f]
        last = os.path.join(d, "last.txt"); res = os.path.join(d, "result.png")
        cmd += ["--json", "-o", last, "-"]
        text = (prompt + "\n\nMake exactly one image with your built-in image generation tool, with a transparent background, "
                "using the attached images as the references in the order given. Save the result unchanged as result.png in "
                "the current folder. Do not draw it with code, do not edit it afterwards, do nothing else.\n")
        count()
        for attempt in range(2):
            pace()
            out, err = run_codex(cmd, d, text)
            if os.path.exists(res):
                break
            words = open(last, encoding="utf-8").read() if os.path.exists(last) else ""
            code, tail = codex_failure(out, err, words)
            if code == 10 and attempt == 0:
                wait(60); continue
            stop(code, "codex made no image: " + tail)
        shutil.move(res, a.out)                        # first of all keep the image: it is paid for
        try:
            from PIL import Image
            with Image.open(a.out) as im:
                im.load()
                if im.mode != "RGBA" or im.getchannel("A").getextrema()[0] > 16:
                    print("warning: no transparent background in this image; check_grid.py will fail it", file=sys.stderr)
        except ImportError:
            print("warning: Pillow is missing here, the background was not looked at (run setup.sh)", file=sys.stderr)
    finally:
        shutil.rmtree(d, ignore_errors=True)


if prov == "codex":
    with_codex(); print("saved", a.out); sys.exit()

if not cfg.get("model"):
    stop(2, f"no model named for {prov}: set it in pet-config.json")
key = os.environ.get(cfg.get("api_key_env", ""), "")
if not key:
    stop(11, f"environment variable {cfg.get('api_key_env')} is not set")
if len(a.refs) > (16 if prov == "openai" else 14):
    stop(2, "too many reference images")


def post(url, data, headers):
    count()
    for attempt in range(4):
        pace()
        try:
            with urllib.request.urlopen(urllib.request.Request(url, data=data, headers=headers), timeout=240) as r:
                return json.load(r)
        except urllib.error.HTTPError as e:
            body = e.read().decode("utf-8", "replace")[:600]
            if "insufficient_quota" in body:
                stop(15, f"HTTP {e.code}: {body}")
            if e.code == 429 and attempt < 3:
                wait(60); continue
            stop({429: 10, 401: 11, 403: 11, 400: 12}.get(e.code, 14), f"HTTP {e.code}: {body}")
        except (urllib.error.URLError, TimeoutError) as e:
            stop(14, f"no answer from the image service: {e}")


if prov == "openai":
    b = uuid.uuid4().hex; parts = []
    def field(name, value):
        parts.append(f'--{b}\r\nContent-Disposition: form-data; name="{name}"\r\n\r\n{value}\r\n'.encode())
    field("model", cfg["model"]); field("prompt", prompt); field("background", "transparent")
    field("output_format", "png"); field("size", a.size)
    for r in a.refs:
        mt = mimetypes.guess_type(r)[0] or "image/png"
        parts.append(f'--{b}\r\nContent-Disposition: form-data; name="image[]"; filename="{os.path.basename(r)}"\r\n'
                     f'Content-Type: {mt}\r\n\r\n'.encode() + open(r, "rb").read() + b"\r\n")
    parts.append(f"--{b}--\r\n".encode())
    res = post(cfg.get("base_url", "https://api.openai.com/v1") + "/images/edits", b"".join(parts),
               {"Authorization": "Bearer " + key, "Content-Type": f"multipart/form-data; boundary={b}"})
    open(a.out, "wb").write(base64.b64decode(res["data"][0]["b64_json"]))
else:
    prompt = prompt.replace("transparent background with real alpha transparency", "plain flat pure green (#00FF00) background") \
        + "\n\nBackground: one flat pure green colour (#00FF00) everywhere outside the animal, no gradient, no shadow; no green on the animal."
    parts = [{"text": prompt}] + [{"inline_data": {"mime_type": mimetypes.guess_type(r)[0] or "image/png",
                                                   "data": base64.b64encode(open(r, "rb").read()).decode()}} for r in a.refs]
    res = post(f"https://generativelanguage.googleapis.com/v1/models/{cfg['model']}:generateContent",
               json.dumps({"contents": [{"parts": parts}], "generationConfig": {"responseModalities": ["IMAGE"]}}).encode(),
               {"x-goog-api-key": key, "Content-Type": "application/json"})
    found = [p.get("inline_data") or p.get("inlineData") for c in res.get("candidates", []) for p in c.get("content", {}).get("parts", [])
             if not p.get("thought")]
    img = next((x for x in found if x), None)
    if img is None:
        stop(12, "no image in the answer: " + json.dumps(res)[:400])
    raw = a.out + ".green.png"; open(raw, "wb").write(base64.b64decode(img["data"]))
    green_to_alpha(raw, a.out)
print("saved", a.out)
