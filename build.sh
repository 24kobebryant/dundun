#!/bin/sh
# 编译成 build/CatPets.app（只需要 Xcode 命令行工具里的 swiftc）
set -e
cd "$(dirname "$0")"
# 应用叫什么只在这里定：访达、启动台、聚焦搜索、菜单和弹窗里的名字都从这三个变量来。
# 改名只改这里。不要动下面的 bundle id、可执行文件名 CatPets 和 ~/Library/Application Support/CatPets：
# 偏好、素材、套接字、Claude Code 钩子的路径都认它们，动了用户就得重新设置。
APP_FILE="DunDun"        # 应用包文件名（DunDun.app），也是英文系统里显示的名字
APP_NAME_EN="DunDun"
APP_NAME_ZH="蹲蹲"        # 中文系统里显示的名字
APP="${CATPETS_OUT:-build}/CatPets.app"   # 编译产物的位置不变；装进“应用程序”时改名成 $APP_FILE.app
# 通用二进制：Apple 芯片（arm64）和 Intel（x86_64）各编一份再合起来。
# CATPETS_ARCH=native 只编本机这一种（开发时快一倍）；也可以写 arm64 或 x86_64。
# 先编到临时位置，编过了才换掉旧的应用包（编不过时旧的还在，照样能用）
BIN_DIR=$(mktemp -d)
BIN="$BIN_DIR/CatPets"
case "${CATPETS_ARCH:-universal}" in
  universal)
    TMP=$(mktemp -d)
    for A in arm64 x86_64; do
      swiftc -O -target "$A-apple-macos11.0" -o "$TMP/CatPets-$A" Sources/*.swift -framework AppKit
    done
    lipo -create "$TMP/CatPets-arm64" "$TMP/CatPets-x86_64" -output "$BIN"
    rm -rf "$TMP" ;;
  native) swiftc -O -j "${CATPETS_JOBS:-4}" -o "$BIN" Sources/*.swift -framework AppKit ;;
  *) swiftc -O -target "$CATPETS_ARCH-apple-macos11.0" -o "$BIN" Sources/*.swift -framework AppKit ;;
esac
[ -d "$APP" ] && chmod -R u+w "$APP"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
mv "$BIN" "$APP/Contents/MacOS/CatPets"
rm -rf "$BIN_DIR"
cp hooks/catpets-claude-hook.sh tools/claude_hooks.py "$APP/Contents/Resources/"
# 钩子的编译版（省掉每次起 sh 和 curl）：和应用一样的架构
case "${CATPETS_ARCH:-universal}" in
  universal) HOOK_ARCH="-arch arm64 -arch x86_64" ;;
  native) HOOK_ARCH="" ;;
  *) HOOK_ARCH="-arch $CATPETS_ARCH" ;;
esac
cc -O2 -Wall $HOOK_ARCH -mmacosx-version-min=11.0 -o "$APP/Contents/Resources/catpets-claude-hook" hooks/catpets-claude-hook.c
chmod +x "$APP/Contents/Resources/catpets-claude-hook.sh" "$APP/Contents/Resources/claude_hooks.py"
# “添加宠物”要的：启动任务的脚本、示例宠物、“写实 / Q 版”的两张小示例图、制作工具（skill）。
mkdir -p "$APP/Contents/Resources/job-kit"
cp job-kit/launch.sh "$APP/Contents/Resources/job-kit/"
chmod +x "$APP/Contents/Resources/job-kit/launch.sh"
cp -R samples "$APP/Contents/Resources/samples"
cp -R style-examples "$APP/Contents/Resources/style-examples"
# 制作工具（pet-skill/）：默认带仓库里的这一份。CATPETS_BUNDLE_SKILL=<目录> 换成别的一份，
# =none 不带（这样编出来的应用里“用照片做一只”的入口不出现）。运行时不往里写任何东西。
# 版本由内容算出来，写在 skill/VERSION：应用靠它保证一只宠物从头到尾用同一版工具。
SKILL_SRC="${CATPETS_BUNDLE_SKILL:-pet-skill}"
SKILL_VER=""
if [ "$SKILL_SRC" != none ]; then
  SKILL_VER="src-$(cd "$SKILL_SRC" && find . -type f ! -name .DS_Store ! -path '*/__pycache__/*' ! -path './tools/*' | LC_ALL=C sort | while IFS= read -r f; do printf '%s\n' "$f"; cat "$f"; done | md5 -q | cut -c1-12)"
fi
if [ -n "$SKILL_SRC" ] && [ "$SKILL_SRC" != none ]; then
  for f in SKILL.md scripts/setup.sh scripts/job.py; do
    [ -s "$SKILL_SRC/$f" ] || { echo "制作工具不完整，缺 ${f}：$SKILL_SRC" >&2; exit 1; }
  done
  # 两边说话靠同一份 job.py：不一样就不编
  cmp -s "$SKILL_SRC/scripts/job.py" job-kit/job.py || { echo "制作工具里的 scripts/job.py 和 job-kit/job.py 不一样，先对齐" >&2; exit 1; }
  cp -R "$SKILL_SRC" "$APP/Contents/Resources/skill"
  [ -n "$SKILL_VER" ] && printf '%s\n' "$SKILL_VER" > "$APP/Contents/Resources/skill/VERSION"
  rm -rf "$APP/Contents/Resources/skill/tools"
  find "$APP/Contents/Resources/skill" -name __pycache__ -type d -prune -exec rm -rf {} +
  find "$APP/Contents/Resources/skill" -name '.DS_Store' -delete
  find "$APP/Contents/Resources/skill" -type f -exec chmod 644 {} +
  find "$APP/Contents/Resources/skill" -type d -exec chmod 755 {} +
fi
# 应用图标（访达、启动台、关于面板）。菜单栏的爪印是代码里画的，不用它。
cp icon/DunDun.icns "$APP/Contents/Resources/DunDun.icns"
# 可选：把一份素材打进应用包（CATPETS_BUNDLE_PETS=<素材目录>）。默认不打：素材放在
# ~/Library/Application Support/CatPets/pets，和代码分开，应用包只有 1 MB 多。
if [ -n "${CATPETS_BUNDLE_PETS:-}" ]; then
  mkdir -p "$APP/Contents/Resources/pets"
  cp -R "$CATPETS_BUNDLE_PETS"/. "$APP/Contents/Resources/pets/"
fi
# CATPETS_HIDE_IMPORT=1：菜单里不放“导入 GPT 宠物…”
HIDE_IMPORT=""
[ "${CATPETS_HIDE_IMPORT:-0}" = 1 ] && HIDE_IMPORT="  <key>CatPetsHideImport</key><true/>"
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>$APP_NAME_EN</string>
  <key>CFBundleDisplayName</key><string>$APP_FILE</string>
  <key>LSHasLocalizedDisplayName</key><true/>
  <key>CFBundleDevelopmentRegion</key><string>en</string>
  <key>CFBundleLocalizations</key><array><string>en</string><string>zh-Hans</string><string>zh-Hant</string></array>
  <key>CFBundleIdentifier</key><string>local.aiwander.catpets</string>
  <key>CFBundleExecutable</key><string>CatPets</string>
  <key>CFBundleIconFile</key><string>DunDun</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>0.5</string>
  <key>CFBundleVersion</key><string>8</string>
  <key>LSMinimumSystemVersion</key><string>11.0</string>
  <key>LSUIElement</key><true/>
  <key>NSHighResolutionCapable</key><true/>
$HIDE_IMPORT
</dict>
</plist>
PLIST
# 各语言下显示的名字（访达、启动台、聚焦搜索；应用自己的菜单和弹窗也读这里）
for L in en zh-Hans zh-Hant; do
  mkdir -p "$APP/Contents/Resources/$L.lproj"
  if [ "$L" = en ]; then N="$APP_NAME_EN"; else N="$APP_NAME_ZH"; fi
  printf '"CFBundleDisplayName" = "%s";\n"CFBundleName" = "%s";\n' "$N" "$N" > "$APP/Contents/Resources/$L.lproj/InfoPlist.strings"
done
printf '%s\n' "$APP_FILE" > "$APP/Contents/Resources/app-file-name"
# 包里的文件主人都要能写：从网上下载的要先解除系统拦截（xattr -dr com.apple.quarantine），只读的文件会报一串错
chmod -R u+w "$APP"
codesign --force --sign - "$APP" >/dev/null 2>&1 || true
echo "好了：$APP"
