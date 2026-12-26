#!/usr/bin/env python3
"""给 Claude Code 装上或卸掉桌宠的联动钩子。

用法: claude_hooks.py install [--notify-only] | uninstall | status
      可选 --settings <路径>（默认 ~/.claude/settings.json）、--support-dir <目录>

- install：把钩子程序（编译版）复制到 ~/Library/Application Support/CatPets/，再把条目写进 settings.json。
  条目写成 command + args，Claude Code 直接启动它，不经 shell。
  默认装“可交互”的一套（气泡里批准、回复、停止）；--notify-only 只装状态通知，全部后台运行、不做任何决定。
- 只动 hooks 下面我们自己的条目（命令里带 catpets-claude-hook），重复安装会先清掉旧条目再加。
  以前的写法（"…/catpets-claude-hook.sh" 模式）照样认得，status 末尾标 legacy，再装一次就换成新写法。
  新写法但缺后来加的 MessageDisplay 时标 missing，再装一次就补上。
- 每次写之前先把原文件备份成 settings.json.catpets-backup-<时间>。
- 原有内容、键的顺序都保留；uninstall 只删我们加的条目。
"""
import json
import os
import shutil
import sys
import time

MARK = "catpets-claude-hook"
LEGACY_SCRIPT = "catpets-claude-hook.sh"
EVENTS = [
    "SessionStart", "UserPromptSubmit", "PreToolUse", "PostToolUse", "PostToolUseFailure",
    "PermissionRequest", "Notification", "Stop", "StopFailure", "Interrupt", "SessionEnd",
    "MessageDisplay",
]
# 后来才加的：缺它别的都照常用，状态仍算装好，末尾标 missing
OPTIONAL = {"MessageDisplay"}
HERE = os.path.dirname(os.path.abspath(__file__))
SOURCES = [os.environ.get("CATPETS_HOOK_BIN") or "", os.path.join(HERE, MARK)]
DEFAULT_SUPPORT = os.path.expanduser("~/Library/Application Support/CatPets")


def entry(hook, event, interactive):
    """一个事件对应的钩子条目。Stop 只报状态（以前挂着等回复的那种不用了）"""
    def head(mode):
        return {"type": "command", "command": hook, "args": [mode]}
    if interactive:
        if event == "PermissionRequest":
            # 同步：等气泡里的点击；钩子自己最多等 620 秒，这里略大一点
            return dict(head("permission"), timeout=630)
        if event == "PreToolUse":
            # 同步但很快：只有点过“停止”才会有输出
            return dict(head("pretool"), timeout=5)
    # MessageDisplay 每说一小段就来一次：后台跑，超时给得更短
    return dict(head("event"), **{"async": True, "timeout": 3 if event == "MessageDisplay" else 5})


def is_legacy(h):
    """以前的写法：没有 args，经 shell 启动脚本"""
    return not isinstance(h.get("args"), list)


def opt(argv, name, default):
    return argv[argv.index(name) + 1] if name in argv else default


def load(path):
    if not os.path.exists(path):
        return {}, False
    with open(path, encoding="utf-8") as f:
        text = f.read()
    if not text.strip():
        return {}, True
    data = json.loads(text)
    if not isinstance(data, dict):
        raise ValueError("settings.json 顶层不是对象")
    return data, True


def is_ours(h):
    return isinstance(h, dict) and MARK in str(h.get("command", ""))


def our_entries(data):
    """{事件: [我们的条目]}"""
    hooks = data.get("hooks")
    found = {}
    if isinstance(hooks, dict):
        for ev, groups in hooks.items():
            if not isinstance(groups, list):
                continue
            mine = [h for g in groups if isinstance(g, dict) for h in (g.get("hooks") or []) if is_ours(h)]
            if mine:
                found[ev] = mine
    return found


def strip(data):
    """删掉我们的条目，返回删了几条"""
    hooks = data.get("hooks")
    n = 0
    if not isinstance(hooks, dict):
        return 0
    for ev in list(hooks.keys()):
        groups = hooks[ev]
        if not isinstance(groups, list):
            continue
        kept = []
        for g in groups:
            if isinstance(g, dict) and isinstance(g.get("hooks"), list):
                mine = [h for h in g["hooks"] if is_ours(h)]
                if mine:
                    n += len(mine)
                    rest = [h for h in g["hooks"] if not is_ours(h)]
                    if not rest:
                        continue
                    g["hooks"] = rest
            kept.append(g)
        if kept:
            hooks[ev] = kept
        else:
            del hooks[ev]
    if not hooks:
        del data["hooks"]
    return n


def write(path, data, existed):
    backup = None
    if existed:
        backup = path + ".catpets-backup-" + time.strftime("%Y%m%d-%H%M%S")
        shutil.copy2(path, backup)
    os.makedirs(os.path.dirname(path), exist_ok=True)
    tmp = path + ".catpets-tmp"
    with open(tmp, "w", encoding="utf-8") as f:
        json.dump(data, f, ensure_ascii=False, indent=2)
        f.write("\n")
    os.replace(tmp, path)
    return backup


def main(argv):
    if len(argv) < 2 or argv[1] not in ("install", "uninstall", "status"):
        print(__doc__)
        return 2
    path = opt(argv, "--settings", os.path.expanduser("~/.claude/settings.json"))
    support = opt(argv, "--support-dir", DEFAULT_SUPPORT)
    dest = os.path.join(support, MARK)
    try:
        data, existed = load(path)
    except Exception as e:  # 读不懂就不碰
        print("settings.json 读不了，没有改动：%s" % e)
        return 1
    cmd = argv[1]
    if cmd == "status":
        mine = our_entries(data)
        if not mine:
            print("not-installed")
        elif set(EVENTS) - set(mine) - OPTIONAL:
            print("partial %d" % len(mine))
        else:
            sync = any(not h.get("async") for hs in mine.values() for h in hs)
            legacy = any(is_legacy(h) for hs in mine.values() for h in hs)
            print("installed %s %d%s" % ("interactive" if sync else "notify", len(mine), " legacy" if legacy else " missing" if set(EVENTS) - set(mine) else ""))
        return 0
    if cmd == "uninstall":
        n = strip(data)
        if n == 0:
            print("本来就没有装，没有改动。")
            return 0
        backup = write(path, data, existed)
        for f in (dest, os.path.join(support, LEGACY_SCRIPT)):
            if os.path.exists(f):
                os.remove(f)
        print("已移除 %d 条。改之前的备份：%s" % (n, backup))
        return 0
    # install
    src = next((s for s in SOURCES if s and os.path.exists(s)), None)
    if not src:
        print("找不到钩子程序 %s" % MARK)
        return 1
    hooks = data.get("hooks", {})
    if not isinstance(hooks, dict):
        print("settings.json 里的 hooks 不是对象，没有改动。")
        return 1
    for ev in EVENTS:
        if not isinstance(hooks.get(ev, []), list):
            print("hooks.%s 不是数组，没有改动。" % ev)
            return 1
    os.makedirs(support, mode=0o700, exist_ok=True)
    os.chmod(support, 0o700)
    tmp = dest + ".tmp"
    shutil.copyfile(src, tmp)
    os.chmod(tmp, 0o755)
    os.replace(tmp, dest)
    strip(data)
    hooks = data.setdefault("hooks", {})
    interactive = "--notify-only" not in argv
    for ev in EVENTS:
        hooks.setdefault(ev, []).append({"hooks": [entry(dest, ev, interactive)]})
        if interactive and ev == "PreToolUse":
            # 状态通知另走一条后台的，不占用同步那条的时间
            hooks[ev].append({"hooks": [entry(dest, ev, False)]})
    backup = write(path, data, existed)
    print("已加上 %d 个事件的钩子（%s）。改之前的备份：%s" % (
        len(EVENTS), "含气泡批准、回复、停止" if interactive else "只有状态通知",
        backup or "（原来没有这个文件）"))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
