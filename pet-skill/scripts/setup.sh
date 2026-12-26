#!/bin/sh
# Install what the scripts need. Safe to run again: returns at once when everything is there.
#   sh scripts/setup.sh                 Python packages into the current Python, the frame tool into ./tools/
#   sh scripts/setup.sh --env DIR       everything into DIR: its own Python environment (DIR/bin/python3), the
#                                       frame tool (DIR/tools/), and DIR/env.sh with the variables the scripts read.
#                                       Nothing is written to this folder or to the person's own Python.
#   --no-rife                           leave out the frame-interpolation tool (chibi style without in-betweens)
# The frame tool (rife-ncnn-vulkan) comes from its GitHub release, about 430 MB to download, 40 MB kept. It is not
# part of this skill; its licence is in the unpacked folder. imageio-ffmpeg brings a ffmpeg program for the preview
# videos when the machine has none.
set -eu
ENV_DIR=""; RIFE=1
while [ $# -gt 0 ]; do
  case "$1" in
    --env) [ $# -ge 2 ] || { echo "--env needs a folder" >&2; exit 2; }; ENV_DIR=$2; shift 2 ;;
    --no-rife) RIFE=0; shift ;;
    *) echo "unknown option: $1" >&2; exit 2 ;;
  esac
done
STAMP=2                                    # raise when the list below changes
PKGS="pillow numpy scipy imageio-ffmpeg"
V=20221029

if [ -n "$ENV_DIR" ]; then
  mkdir -p "$ENV_DIR"; ENV_DIR=$(cd "$ENV_DIR" && pwd)
  if [ -f "$ENV_DIR/ready-$STAMP-$RIFE" ] && "$ENV_DIR/bin/python3" -c "" 2>/dev/null; then echo "ready: $ENV_DIR"; exit 0; fi
  TOOLS="$ENV_DIR/tools"
else
  TOOLS="$(cd "$(dirname "$0")/.." && pwd)/tools"
fi

# A Python of 3.9 or newer.  On a Mac without developer tools /usr/bin/python3 only opens an install window: skip it.
good() { "$1" -c 'import sys; sys.exit(sys.version_info < (3, 9))' 2>/dev/null; }
PY=""
for c in python3 /opt/homebrew/bin/python3 /usr/local/bin/python3 /usr/bin/python3; do
  p=$(command -v "$c" 2>/dev/null) || continue
  if [ "$p" = /usr/bin/python3 ] && [ "$(uname -s)" = Darwin ] && ! xcode-select -p >/dev/null 2>&1; then continue; fi
  if good "$p"; then PY=$p; break; fi
done
if [ -z "$PY" ]; then echo "没有找到 Python 3.9 或更新的版本：请先从 python.org 安装 Python 3，再继续" >&2; exit 3; fi

if [ -n "$ENV_DIR" ]; then
  "$ENV_DIR/bin/python3" -c "import pip" 2>/dev/null || "$PY" -m venv "$ENV_DIR" \
    || { echo "Python 环境没有建成：请从 python.org 重新安装 Python 3" >&2; exit 3; }
  PY="$ENV_DIR/bin/python3"
fi
"$PY" -m pip install --quiet --disable-pip-version-check $PKGS || { echo "Python 组件没有装上：请检查网络后重试" >&2; exit 4; }

RD=""
if [ $RIFE = 1 ]; then
  case "$(uname -s)" in
    Darwin) P=macos;  SUM=4a63a1f3c9c715773c57d2ee51df1b315ed20cd6c63103e45c483ecc4400b595 ;;
    Linux)  P=ubuntu; SUM=1e2c7ee7fa7daa326542d50622f0afedc80cf6f1858bda411d16385ffa5cdf68 ;;
    *) echo "On Windows download rife-ncnn-vulkan-$V-windows.zip by hand and set RIFE_DIR" >&2; exit 5 ;;
  esac
  N="rife-ncnn-vulkan-$V-$P"; RD="$TOOLS/$N"
  if [ ! -x "$RD/rife-ncnn-vulkan" ]; then
    mkdir -p "$TOOLS"; T=$(mktemp -d "$TOOLS/.get-XXXXXX"); trap 'rm -rf "$T"' EXIT
    curl -fL --retry 3 -sS -o "$T/rife.zip" "https://github.com/nihui/rife-ncnn-vulkan/releases/download/$V/$N.zip" \
      || { echo "补帧工具没有下载成功：请检查网络后重试" >&2; exit 4; }
    "$PY" - "$T" "$N" "$SUM" <<'PYEOF' || { echo "补帧工具下载不完整：请重试" >&2; exit 4; }
import hashlib, os, sys, zipfile
t, n, want = sys.argv[1:]
h = hashlib.sha256()
with open(os.path.join(t, "rife.zip"), "rb") as f:
    for b in iter(lambda: f.read(1 << 20), b""):
        h.update(b)
if h.hexdigest() != want:
    sys.exit("checksum differs")
with zipfile.ZipFile(os.path.join(t, "rife.zip")) as z:      # only the program and the one model that is used
    for m in z.namelist():
        if m.startswith(n + "/rife-v4.6/") or m in (n + "/rife-ncnn-vulkan", n + "/LICENSE", n + "/README.md"):
            z.extract(m, t)
PYEOF
    chmod +x "$T/$N/rife-ncnn-vulkan"; rm -rf "$RD"; mv "$T/$N" "$RD"
  fi
fi

if [ -n "$ENV_DIR" ]; then
  q=$(printf '%s' "$RD" | sed "s/'/'\\\\''/g")
  printf "export RIFE_DIR='%s'\n" "$q" > "$ENV_DIR/env.sh.tmp" && mv "$ENV_DIR/env.sh.tmp" "$ENV_DIR/env.sh"
  : > "$ENV_DIR/ready-$STAMP-$RIFE"
  echo "ready: $ENV_DIR"
elif [ -n "$RD" ]; then
  echo "ready; the scripts find the frame tool in $RD by themselves"
fi
