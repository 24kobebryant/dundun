# 蹲蹲 DunDun

![示例宠物在打招呼](docs/sample-wave.gif)

把你家的猫或狗放到 Mac 桌面上。它平时蹲着，偶尔溜达；你用 Claude Code 干活时，它会告诉你哪个会话在跑、哪个在等你批准、哪个做完了。

[English](README.en.md)

## 能做什么

- **桌面宠物**：可以同时放好几只，能拖动，会待机、走动、打招呼，互相让路。
- **看着 Claude Code**：宠物头顶的气泡写着哪个项目、哪个会话、做到哪了。要批准时，直接在气泡里点“批准”或“拒绝”。
- **用自己的照片做一只**：放几张猫或狗的照片，由你自己电脑上的 Claude Code 或 Codex 照着画，写实和 Q 版可选。应用不带任何账号或密钥，画图用的是你自己的额度。

## 需要什么

- macOS 11 或更新的版本。
- 想让宠物跟着会话走：装了 [Claude Code](https://code.claude.com/docs)。
- 想用照片做宠物：
  - Codex 0.122.0 或更新，或者 Claude Code 2.1.101 或更新。只装一个的话推荐 Codex，它自带画图，一个就能从头做到尾；Claude Code 要借本机的 Codex 画，或者按提示手动贴图。
  - Python 3.9 或更新的版本。
  - Apple 芯片的 Mac 要 macOS 12 或更新的版本。

## 安装

目前要自己编译，只需要 Xcode 命令行工具：

```bash
xcode-select --install        # 装过就跳过
git clone https://github.com/24kobebryant/dundun.git
cd dundun
./build.sh
cp -R build/CatPets.app /Applications/DunDun.app
open /Applications/DunDun.app
```

自己编译的应用一般不会被 macOS 拦。

**如果你用的是别人编好的应用**：蹲蹲没有加入苹果开发者计划，也没有做过公证，第一次打开会被 macOS 拦下。确认来源可信后，先双击打开一次，再到“系统设置 → 隐私与安全性”往下翻，点“仍要打开”，然后在弹出的提示里点“打开”。步骤见[苹果的说明](https://support.apple.com/zh-cn/102445)。找不到“仍要打开”时，也可以在终端里执行下面这句，再打开应用；它会去掉 macOS 给下载文件加的拦截标记，所以只对你信得过的来源用：

```bash
xattr -dr com.apple.quarantine /Applications/DunDun.app
```

不放心就自己编译。

打开后菜单栏会多一个爪印，应用没有程序坞图标。

## 怎么用

第一次打开会有欢迎窗口，三件事都可以跳过：

1. **放一只示例宠物**：一只 Q 版橘猫，只有待机和打招呼两个动作，不会走路。
2. **用自己的照片做一只**：见下一节。
3. **连上 Claude Code**：会往 `~/.claude/settings.json` 里加几条钩子配置，改之前先备份。之后随时能在爪印菜单里点“移除 Claude Code 联动配置”。

其他都在爪印菜单里：选哪几只出来、大小、暂停走动、显示气泡、气泡里显不显示任务内容。右键点宠物也能打开。

点一下气泡就去到那个会话：

- 开在终端或编辑器里的，把那个应用带到前面，具体是哪个窗口要你自己找。
- 开在 Claude 桌面应用里的，在 Claude 里打开那个会话或讨论串。

同时有几个会话时，气泡是一张列表，点哪一行就去哪个；带内容的那一行先展开，再点右边的箭头。做完了或在问你的时候，气泡里还能打一句回复：它替你复制好并带你过去，粘贴和回车由你自己来。

做完的会话点过就从气泡里收走，没点的 10 分钟后收；在等你批准的一直留着。

## 加自己的宠物

爪印菜单 → 宠物 → “添加宠物…”：

1. 放 3 到 6 张照片，至少一张拍到全身（头、脚、尾巴都在画面里），最好有一张正面全身照。
2. 选写实或 Q 版，起个名字。
3. 应用会打开终端，由你的 Claude Code 或 Codex 开始画。Claude Code 会先问要不要信任这个文件夹（Trust this folder?），用方向键选“Yes, I trust this folder”再按回车；直接按回车是退出。Codex 也可能先问一两句。画完两张定妆照会先问你像不像，你说像才继续。
4. 做好后自动出现在桌面上。少了哪些动作、有什么小毛病，在“宠物 → 关于<名字>…”里看。

做一只一般要 3 到 5 个小时，可以开着过夜，别合上盖子。中途额度用完了：

- **Claude Code**：用账号登录、一天以内能恢复的，会自己接着做；周额度用完的，等恢复后回应用里点“继续”。
- **Codex**：等恢复后，回那个终端窗口说一句“继续”。

用 Codex 做的时候，你在它的 `config.toml` 里配的 `notify`（比如提示音）在那个终端窗口里暂时不起作用，配置文件不会被改。

不想要的宠物，在爪印菜单的“宠物”里删除。照片可以选要不要一起删，删掉的都进废纸篓。

写实风格一只大约要画 30 张图（上限 40），Q 版约 17 张（上限 22），会用掉你自己账号的额度。写实风格第一次还要下载约 430 MB 的补帧工具。**照片会经你的 Claude Code 或 Codex 发给它们各自的服务商。**

不想从应用里走，也可以把 `pet-skill/` 当成一个技能单独交给自己的编码助手用。已经有动画素材的，照 [docs/pet-format.md](docs/pet-format.md) 写一份 `pet.json`，放进素材文件夹就行。

## 隐私

- 应用本身不联网，没有统计，也没有服务器。钩子通过本机的一个套接字文件把事件交给应用，只有你自己的账号能连。
- 气泡上的字来自 Claude Code 的钩子事件、本机的会话记录，以及 Claude 桌面应用的会话登记（只取编号和标题）。都只放在内存里，不写日志。
- 投屏或录屏时，可以在菜单里关掉“气泡显示任务内容”，只留项目名和状态。等批准时仍会显示完整命令，不然没法判断。
- 做宠物时联网的是你自己的编码助手和安装脚本，不是应用。

## 已知限制

- 界面只有中文。
- 只能感知 Claude Code 的会话，还不支持 Codex 的会话。
- 主要在一台 Intel Mac 上开发和测试。Apple 芯片只在 GitHub 的自动检查里编译和试跑过，还没有人在自己的机器上长期用过，也没在上面从照片完整做过一只，遇到问题请提 issue。
- 部分会话名和项目名，以及点气泡时在 Claude 桌面应用里打开哪个会话，靠的是 Claude 没有公开说明的内部格式。它更新以后，气泡可能会少写几个字，点了可能只把 Claude 带到前面，不影响别的功能。
- 用照片做宠物还在早期，做不好的动作会被去掉，不会硬放进来。走路最难，不保证每只都做得出来；没做成的宠物会待在原地，可以拖着它换地方，制作时窗口里会提前说。做出来的走路，放大看偶尔有一两帧腿不太对，正常大小不显眼。Q 版没有走路。试过和没试过的都列在 [known-limits.md](pet-skill/references/known-limits.md)。
- 只支持猫和狗。
- “导入 GPT 宠物”只用自己造的文件测过，还没用真的 Codex 宠物试过。

## 卸载

先在爪印菜单里点“移除 Claude Code 联动配置”，再退出应用，然后删掉：

```
/Applications/DunDun.app
~/Library/Application Support/CatPets/     （你做的宠物也在里面，想留就先拷出来）
~/Library/Caches/CatPets/
~/Library/Preferences/local.aiwander.catpets.plist
```

## 自己编译

`./build.sh` 默认同时编 Apple 芯片和 Intel 两种，产物在 `build/CatPets.app`（内部代号是 CatPets，装的时候改名）。常用的开关：

| 写法 | 作用 |
| --- | --- |
| `CATPETS_ARCH=native ./build.sh` | 只编本机这一种，快一倍 |
| `CATPETS_OUT=<目录> ./build.sh` | 换个地方放产物 |
| `CATPETS_BUNDLE_SKILL=none ./build.sh` | 不带制作工具，应用里就没有“用照片做一只” |

编好后可以跑 `python3 tools/smoke-test.py`，它会在后台把应用真的开起来查一遍，不碰你装好的那份和你的配置，一分钟左右。

目录：

| 位置 | 内容 |
| --- | --- |
| `Sources/` | 应用（Swift，AppKit，没有第三方依赖） |
| `hooks/`、`tools/claude_hooks.py` | Claude Code 的钩子程序和装卸脚本 |
| `pet-skill/` | 照片变宠物的制作工具，可以单独用 |
| `job-kit/` | 应用和制作工具之间的约定，`python3 job-kit/test_kit.py samples/dami-chibi` 可以自测 |
| `samples/`、`style-examples/`、`icon/` | 示例宠物、画风示例、图标 |

## 许可证

代码用 [MIT](LICENSE)。图片素材和第三方内容的来源见 [CREDITS.md](CREDITS.md)。

蹲蹲是个人项目，和 Anthropic、OpenAI、Apple 都没有关系。
