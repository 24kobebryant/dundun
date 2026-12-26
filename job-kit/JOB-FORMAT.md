# 任务文件夹约定（格式 1）

蹲蹲（DunDun）应用和“照片变桌宠”skill 之间只通过一个文件夹说话。应用不认识任何一家 agent，skill 不认识应用；谁能读写这些文件，谁就能接上。

- `job.py`：skill 一侧读写任务文件夹的唯一工具（放进 skill 的 `scripts/`）。skill 不直接写 `status.json`。
- `launch.sh`：应用用来启动或继续一个任务的脚本（放进应用包）。
- `check_job.py`：检查一个任务文件夹是否合约定，两边自测都用它。
- `fake_agent.py`：假装是 agent，不生图就把所有状态走一遍，应用联调用。
- `test_kit.py`：上面几样的自测。

## 位置

| 东西 | 默认位置 | 说明 |
| --- | --- | --- |
| 任务 | `~/Library/Application Support/CatPets/jobs/<job_id>/` | `job_id` = `年月日-时分秒-四位十六进制`，等于文件夹名 |
| skill | 应用包里的一份，或 `…/CatPets/skill/` | 只读，运行时不往里写任何东西 |
| skill 的 Python 环境 | `…/CatPets/skill-env/` | 所有任务共用，不碰用户自己的 Python |

应用叫蹲蹲（DunDun），但资源库文件夹这一版仍叫 `CatPets`，因为用户已装的联动配置指向它。路径都由应用当参数传，skill 里不写死任何一个名字。路径里有空格，脚本必须处处加引号。

## 文件夹里有什么

| 文件 | 谁写 | 内容 |
| --- | --- | --- |
| `request.json` | 应用，写一次不再改 | 要做什么 |
| `photos/` | 应用 | 照片，已转成 `.jpg` 或 `.png`、方向已摆正、去掉了位置信息 |
| `status.json` | skill（`job.py`） | 现在怎样了，应用只读 |
| `answers/<问题 id>.json` | 应用 | 用户对某个问题的回答，每个问题一个文件，写了不改 |
| `inbox/<名字>.png` | 应用 | 手动贴图时用户拖回来的图 |
| `cancel` | 应用 | 空文件，存在就表示用户取消了 |
| `imported.json` | 应用 | 成品已经上桌面：`{"pet_id", "at"}` |
| `review/` | skill | 给用户看的图（定妆照），每一版换新文件名，不覆盖 |
| `work/` | skill | 中间产物，随便放 |
| `out/<宠物 id>/` | skill | 成品包（deskpets-1），完成后不再改 |
| `run/` | `launch.sh`、`./do`、agent 自己、`job.py` | `agent.json`、`exit.json`、`setup.log`、`say.txt`；`do.at` 最近一次用 `./do`；`turn.json` agent 最近一轮怎么开始或结束的；`listener.json` |
| `do` | `launch.sh` | `./do <脚本名> 参数…` 运行 skill 的脚本 |

规则：

- 所有 JSON 都是 UTF-8，先写同目录的临时文件再改名，读的一方永远读到完整的一份。
- 文件里的路径都相对任务文件夹，不许指到外面。应用读之前也要自己查一遍。
- 不认识的字段忽略。`format` 不是 1 就拒绝，并提示更新应用。
- 密钥不进任何文件。

## request.json

```json
{
 "format": 1,
 "job_id": "20261223-120301-3f2a",
 "created_at": "2026-12-23T04:03:01Z",
 "kind": "new",
 "pet": {"id": "tuantuan-3f2a", "name": "团团", "species": "dog", "notes": "左耳有块白"},
 "style": "realistic",
 "photos": [
  {"file": "photos/1.jpg", "view": "front"},
  {"file": "photos/2.jpg", "view": "side"}
 ],
 "images": {"source": "auto"},
 "limits": {"max_images": 40}
}
```

- `kind`：现在只有 `new`。`redo`（重做某几个动作）留给以后。
- `pet.id`：应用定，只用 `a-z 0-9 -`，最多 40 个字符，带随机后缀，所以两只同名的宠物不会撞。成品包的 `id` 必须和它一样。`name` 是用户起的名字，原样显示。
- `species`：`cat` 或 `dog`，用户选的。照片看着不对就用一个 `choice` 问题问用户，不要自己改。
- `style`：`realistic` 或 `chibi`。
- `view`：`front`、`side`、`tail`、`face`、`other`。没有 `front` 也能开始，应用要提示“缺正面全身照，可能不太像”，由用户决定；skill 照样做，靠定妆照确认把关。只有脸部特写、一张全身都没有时不让开始。
- `images.source`：`auto`（按 agent 自带、本机 Codex、已配置的服务、手动的顺序，用第一个能用的）、`agent`、`codex`、`openai`、`gemini`、`manual`。后两类服务可带 `model` 和 `api_key_env`（环境变量的名字，不是密钥）。
- `limits.max_images`：写实 40，Q 版 22。`job.py image` 会数，到顶就拒绝。通常用不满：写实约 30 张，Q 版约 17 张（估的，还没有整套实测）。应用在开始之前要把“大概几张、最多几张、用谁的额度”写清楚。允许用户调低时要提醒：写实低于 34 张，多半就没有走路了。

## status.json

```json
{
 "format": 1,
 "job_id": "20261223-120301-3f2a",
 "seq": 12,
 "state": "running",
 "message": "正在画“打招呼”",
 "step": {"phase": "actions", "index": 4, "total": 7, "title": "画动作", "sub": {"done": 2, "total": 12}},
 "images": {"used": 6, "max": 40},
 "question": null,
 "error": null,
 "last_answer": null,
 "agent": "codex",
 "images_from": "agent",
 "runs": 1,
 "started_at": "2026-12-23T04:03:20Z",
 "updated_at": "2026-12-23T04:11:02Z"
}
```

- `seq` 每写一次加 1。`message` 是直接给用户看的一句中文，不放英文报错。
- `last_answer`：最近一个被 skill 收到的回答的问题 id，还没有时是 `null`。应用靠它知道回答送到了。
- `phase` 依次是 `check` 检查照片和工具、`base` 画定妆照、`likeness` 等你确认像不像、`actions` 画动作、`walk` 画走路、`build` 补帧和打包、`verify` 最后检查。应用只用 `index`、`total`、`title`、`sub` 画进度，不按 `phase` 写死逻辑。

| state | 意思 | 应用显示 |
| --- | --- | --- |
| （没有文件） | agent 还没开始 | “正在启动”，看 `run/` |
| `running` | 在做 | 进度、已用几次生图 |
| `needs_answer` | 等用户，`question` 有内容 | 弹出问题 |
| `failed` | 停了，`error` 有内容 | 原因，`retryable` 为真时给“继续” |
| `done` | 做完了，`result` 有内容 | 校验、导入、上桌面 |
| `cancelled` | 用户取消了 | 收起 |

### 问题和回答

```json
"question": {
 "id": "likeness-1", "kind": "likeness", "text": "这样画像不像团团？",
 "options": [{"id": "yes", "label": "像", "text": false}, {"id": "no", "label": "不像", "text": true}],
 "images": ["review/base-front-1.png", "review/base-side-1.png"],
 "compare": ["photos/1.jpg", "photos/2.jpg"]
}
```

回答写到 `answers/likeness-1.json`：

```json
{"format": 1, "question_id": "likeness-1", "choice": "no", "text": "脸太圆了", "at": "2026-12-23T04:09:00Z"}
```

- `options` 里 `text: true` 的选项带一个输入框。应用按 `options` 通用地画按钮，不认识的 `kind` 也能显示。
- `likeness`：`images` 和 `compare` 并排给用户看。最多三轮（`likeness-1` 到 `likeness-3`），之后 `fail likeness_gave_up`：主人答过三次 “no” 才收，不够就拒绝，退出码 2；失败后重新开始，重新算三次。没有“像”就不许往下画。
- `choice`：普通选择题，比如物种对不上、预算快用完要不要继续。
- `images`：手动贴图。`needs` 里每项有 `name`、`prompt`（提示词文件）、`refs`（按顺序的参考图）、`save_as`。应用把用户拖回来的图存成 `save_as`，全齐了再写回答 `done`。选项只有 `done` 一个，不想做了就用应用自己的“取消制作”。`gen_image` 不给手动的图计数，所以 `images.used` 可能一直是 0，是 0 时应用不用显示。

任何问题的回答都可能带 `text`（主人顺手写的一句话，可能为空），不管选了哪个选项，skill 都要看。

### 出错

`error` = `{"code", "message", "detail", "retryable"}`。`message` 给用户看，`detail` 折叠起来。

| code | 什么时候 |
| --- | --- |
| `no_image_tool` | 没有能画图的工具；应用引导去手动贴图或示例宠物 |
| `not_logged_in` | 画图工具没登录 |
| `rate_limited` | 限流，过几分钟继续 |
| `quota_used_up` | 额度用完 |
| `image_refused` | 画图服务拒绝了这些照片或提示词 |
| `budget_reached` | 到了 `max_images` |
| `photos_unusable` | 照片不能用：看不清、没有宠物，或没有一张拍到整个身体。应用只显示 `message` 这一句，主按钮是“换照片”（回到填表，名字、画风、照片都还在，可以增减），不给“继续”：同样的照片再试还是一样 |
| `likeness_gave_up` | 主人说过三次不像 |
| `tools_missing` | 缺工具 |
| `pack_invalid` | 成品没过检查 |
| `internal` | 其他 |

### 完成

```json
"result": {
 "pack": "out/tuantuan-3f2a",
 "states": ["idle", "waiting", "running-left"],
 "missing": [
  {"state": "roll", "label": "打滚", "why": "not_passed",
   "text": "躺下去那一下缺一个姿势，看着会跳", "detail": "重画了三次，头还是一下子就落到地上"}
 ],
 "review": {"independent": false, "by": "claude", "text": "没有独立复查，只有做它的 agent 自己看过"},
 "notes": ["“打滚”里有一瞬间爪子有点糊，放大才看得出来"],
 "previews": ["review/preview-light.mp4", "review/preview-dark.mp4"]
}
```

- **没过最后检查就不能交付。** `finish` 自己会跑 `check_pack.py --final`：有错误、有毛病、走路不合格、没复查过或复查后又重新打过包，都拒绝，退出码 1，状态留在 `running`。所以 `done` 就等于过了最后检查。没有跳过它的开关。
- `missing`：没做成、也没有替代的动作，从成品包 `pet.json` 的 `missing` 里读，agent 漏报不了。`label` 是动作的中文名；`text` 是给主人看的中文原因，直接显示；`why` 是 `not_drawn` 没画、`not_passed` 没过检查、`build_failed` 没拼成、`not_supported` 这种画风还做不了；`detail` 是写给主人看的中文细节，折叠起来，可以没有：agent 用 `finish --missing '动作=一句原因|更多细节'` 写，竖线后面的就是。成品包 `pet.json` 里的英文细节是给 agent 看的，不进 `status.json`。`walk` 指走路，不是 `states` 里的名字。都做成了就是空列表。
- `review`：有没有另一个没参与制作的 agent 看过成品。应用按 `independent` 是 `true`、`false` 还是没写，各显示固定的一句话，`text` 只留给日志。`independent` 不是 `true` 时必须让主人看到，不能略过。它是 agent 自己填的，程序只能保证复查的就是这一份成品。
- `notes`：做成了、但主人该知道的事，用 `--note` 写，每句一项，中文，一个动作一句，最多五句。首先是复查时看到的细小毛病（桌面上正常看看不出来，不拦交付）。应用在做完的画面上原样列出来，和 `missing` 分开；没有就不显示。
- 必须有 `idle` 和 `waiting`，别的都可以缺。

## 应用怎么做

1. 建文件夹，写照片和 `request.json`，用 `check_job.py` 的规则自查。
2. 预检通过后写一个 `run/start.command`，内容是用绝对路径调 `launch.sh`，用“终端”打开它（`open -a Terminal`，不需要自动化授权）。
3. 监视 `status.json`；另外每几秒看一次 `run/`。
4. 用户回答后写 `answers/<id>.json`，等 `last_answer` 变成这个 id。没变时按下一张表处理，不要看到没反应就重新启动。
5. `done` 之后，做完的画面上写出 `missing` 每一项的 `label` 和 `text`、`notes` 的每一句，以及有没有独立复查。然后自己校验成品包，拷贝到 `pets/` 旁边的临时名字再改名进去，加载成功才写 `imported.json`。校验不过就保留任务，告诉用户原因，不写 `imported.json`。
6. 导入后 `work/` 只清中间文件，**原图和记录要留**：`work/base-*.png`、`work/grids/`、`work/pet.json`、`work/log.md`、`work/archive/`、`work/walk/*.json`。以后补做一个动作靠它们，不然得从头画。成品只拷 `pet.json` 里列到的图，去掉的动作的图不进宠物文件夹。用户删任务时整个文件夹进废纸篓，照片不留别处。
7. 问题的 `text` 要完整显示，能换行，不许截断。

判断 agent 还在不在（不要靠“多久没更新”，画一张图就要一两分钟）：

| `run/` 的样子 | 意思 |
| --- | --- |
| 有 `agent.json`，`pid` 活着 | 在跑，或者停在半路等人说话，见下一节 |
| 有 `agent.json`，`pid` 没了 | 终端窗口被关了，`state` 是 `running` 或 `needs_answer` 时显示“中断了”和“继续” |
| 有 `exit.json`，`reason` 是 `setup_failed` | 工具没装好，给出 `setup.log` |
| 有 `exit.json`，`reason` 是 `agent_ended` | agent 退出了；`state` 还是 `running` 就按“中断了”处理 |
| 都没有 | 用户是用“复制一句话”自己跑的，只能看 `updated_at`，超过 15 分钟说“已经 15 分钟没有新进展了，有的步骤本来就要算很久，也可能是停了” |

agent 起来了但还没调过 `./do job start`（`./do` 已经写好，`status.json` 还没有）：终端里很可能有一句话在等用户。实测 Claude Code 在每个新文件夹都会先问 “Trust this folder?”，默认选项是 “No, exit”，直接按回车就退出（退出码 1）。只问这一次：2.1.326 起 `--add-dir` 带的文件夹也要再问一遍，而且每次启动都问，所以制作工具的文件夹改用只读的放行规则 `Read(//…/**)`；配过钩子的 Codex 会停在 “Hooks need review”；没登录的先要登录。`launch.sh` 会在终端里先说明一遍，应用也要在窗口里说，超过约 30 秒还没 `start` 就明显地提示“去终端看一眼，它在等你回答”。这时就退出了的，不说“中途退出”，说“还没开始就退出了，多半是没有选信任这个文件夹”，给“重新开始”。应用不替用户预先信任，也不改用户的 Claude、Codex 配置。

### 开着，但是停了

agent 说完一轮就停在终端里等人说话，不管任务做没做完：额度用完、登录失效、服务出错、被按了 Esc，或者它自己说完话就停了。这时 `pid` 活着，`state` 还是 `running`。应用靠两个文件认出来：

- `run/do.at`：`./do` 每次开始跑一个脚本就写一行 `<进程号> <脚本名>`。看它的修改时间，和那个进程还在不在。
- `run/turn.json`：agent 最近一轮开始或结束时留下的原话，只看下面几个字段。Claude Code 由 `launch.sh` 用 `--settings` 带上只对这一次会话有效的钩子来写，和用户自己的钩子各跑各的，不改用户的任何配置；Codex 用它的 `notify`。

| `turn.json` | 意思 |
| --- | --- |
| `hook_event_name` 是 `UserPromptSubmit` | 新的一轮开始了，在做 |
| `Stop`，`background_tasks` 和 `session_crons` 都是空的 | 说完话停下了；不是空的就还在等后台的命令，做完会自己接着做 |
| `StopFailure`，`error` 是 `rate_limit` | `last_assistant_message` 里有 “resets …” 的是额度用完了，写着什么时候恢复；没有的是一下子用得太多被限住了，不会自己接着做 |
| `StopFailure`，`error` 是别的 | `authentication_failed` 要重新登录，`server_error` 服务出错，`billing_error` 账单问题，其他一律当作出了错 |
| `Interrupt` | 有人在终端里按停了它 |
| `type` 是 `agent-turn-complete`（Codex） | 说完话停下了。因为出错停下来的（比如额度用完）Codex 不写，只能靠很久没有动静看出来 |

`turn.json` 比 `do.at` 晚、`do.at` 比 `agent.json` 晚、`do.at` 里那个进程不在了，过 20 秒还是这样，就是停了。页面上写停在第几步、为什么，请用户去终端说一句“继续”，已经画好的不会重画。Codex 起会话标题时也会来一条 `agent-turn-complete`，它的 `input-messages` 把开头那句话包在别的话里，不算。派出去的帮手（复查的那个）停下也不算：Claude Code 给它的记录带 `agent_id`，Codex 的没有 `client`，`launch.sh` 不写进 `turn.json`。

额度用完时不用催：Claude Code 2.1.234 起，用 Pro、Max 登录的会话到了恢复时间会自己接着做（实测恢复后约一分钟），终端窗口要开着，电脑要醒着。用接口密钥的和 Codex 不会。

agent 做完任务后终端窗口还开着是正常的，以 `state` 为准。

回答写好了、`last_answer` 还没变时：

| 情况 | 应用怎么做 |
| --- | --- |
| `run/listener.json` 在，它的 `pid` 活着 | 有人在听，两秒内会收到，只等 |
| 没有 listener，agent 的 `pid` 活着，不到 2 分钟 | 正好在两次等待之间，只等 |
| 没有 listener，agent 的 `pid` 活着，超过 2 分钟 | agent 等太久，已经结束了这一轮。提示“回到终端窗口说一句‘继续’”；装了联动的话，也可以由应用经 Stop 钩子把“继续”回给它 |
| agent 的 `pid` 没了 | 没人在听，再走一次第 2 步 |

同一个任务同时只有一个 agent。应用启动前先看 `pid`；`launch.sh` 自己也会再查一次，已经有一个在跑就什么都不动，以 7 退出。

联动钩子：`job wait` 是前台命令，等用户回答期间 agent 的这一轮没有结束，不会触发 Stop 钩子。只有等满约 30 分钟放弃时才结束这一轮。任务会话里 `./do` 之外的命令仍可能要批准，猫照常冒气泡。

“复制一句话”兜底：应用用 `launch.sh <job> <skill> <env> prepare` 只做准备（装工具、写好 `./do`），再给出要复制的那句话（它也写在 `run/say.txt`）。用户在任务文件夹里打开自己的 agent，把它贴进去。

制作要 Claude Code 2.1.101 或更新：更早的（试过 2.0.76）认不出 `Bash(./do job *)` 这种写法，`./do` 全被拒绝。画图要 Codex 0.122.0 或更新：更早的里面 `image_generation` 还关着。`launch.sh` 把环境变量原样传下去：Claude Code 来做时，应用用 `CODEX_BIN` 告诉 `gen_image.py` 借哪一份 Codex。

没放行的命令一律当场拒绝，不停下来问：Claude Code 用 `--permission-mode dontAsk`，Codex 用 `-a never`（老版本没有这个选项就不加）。它要做几个小时，没有人守着终端按键；agent 会换个写法接着做。这不多给任何权限，开头问不问信任文件夹照旧。

## skill 怎么做

`SKILL.md` 加一节 “Job folder mode”，条件是当前文件夹里有 `request.json`。工作目录就是任务文件夹，脚本都用 `./do <脚本名>` 调（例如 `./do build work out`），`job` 的第一个参数由 `./do` 补上。

1. `./do job start --agent <名字>`，再 `./do job show` 读要求。返回 `next: wait` 就先去等那个问题。
2. 每次运行都可能是接着上次做：看 `work/`、`review/`、`out/` 里已有什么，有的不重画。
3. 每换一步 `./do job step <phase>`，画动作时带 `--done N --total N`。补帧打包（`build`）和挑走路（`walk_step`）自己报进度，不用管，应用里能看到做到第几个。
4. 每次生图之前 `./do job image <名字>`；退出码 6 就不许再画。
5. 定妆照存到 `review/`，`./do job ask likeness-1 --kind likeness …`，然后 `./do job wait likeness-1`。退出码 4 就再等（默认一次等 110 秒，因为 Claude Code 的命令默认 2 分钟超时；能把命令超时调长的 agent 可以加 `--timeout 540`，少来回几次），连续等到约 30 分钟仍没有回答就直接结束，问题留着，应用会在用户回答后重新启动。
6. 任何一条命令退出码是 5，表示用户取消了，立刻停。
7. 出错用 `fail`，写一句用户看得懂的中文。
8. 打包之后先复查（`references/review.md`）：另开一个没参与制作的 agent。Claude Code 里用 `reviewer` 这种子 agent，`launch.sh` 已经配好：它只能看文件和填 `review/` 里的表，不能跑任何命令，所以看不了视频，只能看逐帧的图，要在 `by` 里照实写。开不了就自己看，填 `"reviewer": "self"`。`./do review record …` 的退出码：0 通过；1 有桌面上看得出的毛病，按第 9 条改或去掉那个动作；2 表没填完；3 有拿不准的，再另开一个新的 agent（还是 `reviewer` 这种）填 `review/second/` 里的 `form.json` 和 `items.json`，然后 `./do review record out/<宠物 id> review/second/form.json`，这次的结果算数。
9. 成功用 `finish out/<宠物 id>`。它会查 id 和 `idle`，再跑 `check_pack.py --final`（连同复查，要 10 到 20 分钟，不必先单独跑一遍）。退出码 1 就是不许交付，按它说的改；改不好就只去掉那个动作（`./do build work out --leave-out <动作>="原因"`），再用同一张复查表 `record` 一次，没改过的动作不用重看；重新画过的动作要重新复查。`idle` 和 `waiting` 不能去掉，过不了就用 `fail pack_invalid`。走路没过也能交付，会写进 `missing`。缺的动作用 `--missing '<动作>=<中文原因>'` 给主人写清楚，不写就用通用的说法；包里没列的动作写了会报错。复查列出的细小毛病用 `--note '<一句中文>'` 告诉主人，每个动作一句，最多五句。
10. 不在对话里向用户提问，用户看的是应用。应用里也只问两件事：像不像、请他手动贴图。画得好不好不要问主人：他在窗口里只看得到静止小图，判断不了，而且他的“可以”改不了复查结果。细小的写 `--note`，明显的去掉那个动作。被权限拦下也一样：换成 `./do` 里现成的办法，没有就 `ask` 或 `fail`，不许停在终端里等。
11. 全程留在任务文件夹里，不要 `cd` 到别处：放行规则按当前文件夹算，`cd` 走了连 `review/` 里的表都写不进去。命令一条一条写，不要用 `;`、`&&`、循环、`echo $?` 串起来，串起来就不在放行范围里，用户会被问。`message` 要跟着真实在做的事改，没在画图就不写“正在重画”。
12. 要跑几分钟的（`walk_step`、`build`、`review sheets`）放到后台跑，或者超时后把同一条命令再跑一遍，做完的部分会留着。

`./do` 只认下面这些脚本，名单写在 `launch.sh` 的 `SCRIPTS` 里，Claude Code 的放行规则也按它一个一个列，不放行整个文件夹。skill 要给 agent 用新脚本，先在这里加上：

`job`、`gen_image`、`make_prompt`、`show`、`check_grid`、`redraw`、`walk_step`、`check_walk`、`build`、`check_pack`、`review`

`setup.sh` 要支持 `--env <目录>`：在那里建独立的 Python 环境（`<目录>/bin/python3` 必须存在），补帧工具也装在那里，需要的环境变量写进 `<目录>/env.sh`（`./do` 会先读它）。可以反复运行，已经装好时一秒内返回。它在 agent 启动之前、沙箱外面跑，因为 agent 的沙箱可能没有网络，也写不了任务文件夹以外的地方。没有 python3 时退出码非 0，最后一行写清楚缺什么。

## 验证到哪了

- 在 Mac 上用真的 Claude Code 和 Codex 跑过旧版（2026-12-23）：放行规则只让跑 `./do`、写 `work/` 和 `review/`；借 Codex 画图；问“像不像”；掐断后继续。Codex 的沙箱不拦 `./do`。
- 还没在 Mac 上跑过：脚本按名字逐个放行、`reviewer` 子 agent、`finish` 带最后检查。复查的第二遍（退出码 3）也没在真任务里走过。在云端只确认了参数传对、Claude Code 认得这份 `reviewer` 配置；云端没有登录，它实际能不能开起来没试过。
- Codex 自己当主 agent 时能不能另开一个 agent 复查，没试过；开不了就按“没有独立复查”走。
- 手动贴图只有模拟生成器走过。
