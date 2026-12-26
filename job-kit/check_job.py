#!/usr/bin/env python3
"""Check that a job folder follows JOB-FORMAT.md.  Prints every problem; exit 1 if there is one.
  check_job.py <job>
"""
import json, os, re, sys

d = os.path.abspath(sys.argv[1]); bad = []


def load(f, need=False):
    p = os.path.join(d, f)
    if not os.path.exists(p):
        if need:
            bad.append(f + ": missing")
        return None
    try:
        v = json.load(open(p, encoding="utf-8"))
        if isinstance(v, dict):
            return v
        bad.append(f + ": not an object")
    except ValueError as e:
        bad.append("%s: not JSON (%s)" % (f, e))


def want(ok, msg):
    if not ok:
        bad.append(msg)


def file_ok(where, f):
    if not isinstance(f, str) or os.path.isabs(f) or ".." in f.split("/"):
        bad.append("%s: %r must be a path inside the job folder" % (where, f))
    elif not os.path.exists(os.path.join(d, f)):
        bad.append("%s: %s does not exist" % (where, f))


r = load("request.json", True) or {}
if r:
    want(r.get("format") == 1, "request: format must be 1")
    want(r.get("job_id") == os.path.basename(d), "request: job_id differs from the folder name")
    p = r.get("pet") or {}
    want(re.fullmatch(r"[a-z0-9][a-z0-9-]{0,39}", str(p.get("id"))), "request: pet.id must be a-z 0-9 - (at most 40)")
    want(isinstance(p.get("name"), str) and p["name"].strip(), "request: pet.name is empty")
    want(p.get("species") in ("cat", "dog"), "request: pet.species must be cat or dog")
    want(r.get("style") in ("realistic", "chibi"), "request: style must be realistic or chibi")
    ph = r.get("photos") or []
    want(ph, "request: no photos")
    for x in ph:
        file_ok("request.photos", x.get("file"))
        want(str(x.get("file")).lower().endswith((".jpg", ".png")), "request: %s must be .jpg or .png" % x.get("file"))
        want(x.get("view") in ("front", "side", "tail", "face", "other"), "request: photo view %r" % x.get("view"))
    want((r.get("images") or {}).get("source") in ("auto", "agent", "codex", "openai", "gemini", "manual"), "request: images.source")
    want(isinstance((r.get("limits") or {}).get("max_images"), int), "request: limits.max_images")
    want(not re.search(r"sk-[A-Za-z0-9_-]{16,}|AIza[0-9A-Za-z_-]{30,}", json.dumps(r)), "request: looks like it holds an API key")

s = load("status.json")
if s:
    st = s.get("state")
    want(s.get("job_id") == r.get("job_id"), "status: job_id")
    want(st in ("running", "needs_answer", "failed", "done", "cancelled"), "status: state %r" % st)
    want(isinstance(s.get("seq"), int), "status: seq")
    want(isinstance(s.get("message"), str) and s["message"], "status: message is empty")
    want(re.fullmatch(r"\d{4}-\d\d-\d\dT\d\d:\d\d:\d\dZ", str(s.get("updated_at"))), "status: updated_at")
    want("last_answer" in s, "status: last_answer is missing (null when nothing was answered)")
    t = s.get("step") or {}
    want(isinstance(t.get("index"), int) and isinstance(t.get("total"), int) and 1 <= t["index"] <= t["total"], "status: step")
    im = s.get("images") or {}
    want(isinstance(im.get("used"), int) and isinstance(im.get("max"), int) and im["used"] <= im["max"], "status: images")
    q = s.get("question")
    want(bool(q) == (st == "needs_answer"), "status: question must be there exactly when state is needs_answer")
    if q:
        want(re.fullmatch(r"[a-z0-9-]+", str(q.get("id"))), "question: id")
        want(q.get("options"), "question: no options")
        for f in q.get("images", []) + q.get("compare", []):
            file_ok("question", f)
        for n in q.get("needs", []):
            for f in [n.get("prompt")] + n.get("refs", []):
                file_ok("question.needs", f)
    want(bool(s.get("error")) == (st == "failed"), "status: error must be there exactly when state is failed")
    if st == "done":
        res = s.get("result") or {}
        file_ok("result", res.get("pack"))
        m = load(os.path.join(res.get("pack") or "", "pet.json"), True) or {}
        want(m.get("id") == (r.get("pet") or {}).get("id"), "result: pack id differs from the request")
        mi = res.get("missing")
        want(isinstance(mi, list), "result: missing must be a list")
        for x in mi if isinstance(mi, list) else []:
            want(isinstance(x, dict) and all(isinstance(x.get(k), str) and x[k] for k in ("state", "label", "why", "text")),
                 "result.missing: %r needs state, label, why and text" % (x,))
        want({x.get("state") for x in mi or [] if isinstance(x, dict)} == {x.get("state") for x in m.get("missing", [])},
             "result: missing differs from the pack's pet.json")
        rv = res.get("review") or {}
        want(isinstance(rv.get("independent"), bool) and isinstance(rv.get("text"), str) and rv["text"], "result: review needs independent and text")

ad = os.path.join(d, "answers")
for f in sorted(os.listdir(ad)) if os.path.isdir(ad) else []:
    if f.endswith(".json"):
        a = load("answers/" + f) or {}
        want(a.get("question_id") == f[:-5], "answers/%s: question_id" % f)
        want(isinstance(a.get("choice"), str), "answers/%s: choice" % f)

print("\n".join(bad) if bad else "ok")
sys.exit(1 if bad else 0)
