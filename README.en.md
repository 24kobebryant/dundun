# DunDun 蹲蹲

![the sample pet waving](docs/sample-wave.gif)

A macOS menu bar app that puts your cat or dog on the desktop. It sits, wanders about, and tells you which Claude Code session is working, which one waits for your approval and which one is done. You can approve or deny from its bubble, and click the bubble to bring up the terminal or editor it runs in, or the session itself in the Claude desktop app. The interface is in Chinese only; the full documentation is the [Chinese README](README.md).

## Install

You build it yourself; the Xcode command line tools are enough.

```bash
git clone https://github.com/24kobebryant/dundun.git
cd dundun
./build.sh
cp -R build/CatPets.app /Applications/DunDun.app
open /Applications/DunDun.app
```

The app is not notarized by Apple. If you use a copy that somebody else built, macOS blocks it the first time: try to open it once, then go to System Settings → Privacy & Security, click "Open Anyway", and confirm ([Apple's instructions](https://support.apple.com/en-us/102445)). If the button is not there and you trust the source, run `xattr -dr com.apple.quarantine /Applications/DunDun.app` and open it again.

## Your own pet

Paw icon → 宠物 → 添加宠物… takes a few photos and hands them to your own Claude Code or Codex, which draws the animations. When Terminal opens, Claude Code first asks whether to trust the folder: choose "Yes, I trust this folder" with the arrow keys, then press Return (Return alone exits). It uses your own account (about 30 images for the realistic style, 17 for the chibi style; 40 and 22 at most; it usually takes 3 to 5 hours), and the photos go to that provider. The tool is in `pet-skill/` and also works on its own as an agent skill.

## Good to know

- Making a pet needs Codex 0.122.0 or Claude Code 2.1.101, or later, Python 3.9 or later, and macOS 12 or later on Apple silicon. Codex alone is enough; Claude Code has no image tool of its own.
- Requires macOS 11 or later. Developed on one Intel Mac; on Apple silicon it has only been built and smoke-tested by the automatic check on GitHub, not used day to day.
- The app itself makes no network connections. Connecting Claude Code adds hooks to `~/.claude/settings.json` after a backup; the menu removes them again.
- Codex sessions are not supported yet. Walking is the hardest action and does not work out for every pet; a pet without it stays in place and can be dragged. What the photo tool can and cannot do: [known-limits.md](pet-skill/references/known-limits.md).

## License

Code: [MIT](LICENSE). Images and third-party material: [CREDITS.md](CREDITS.md). Not affiliated with Anthropic, OpenAI or Apple.
