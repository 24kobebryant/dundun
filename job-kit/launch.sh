#!/bin/sh
# Start (or go on with) one job in the person's own coding agent.  The app opens this in Terminal.
#   launch.sh <job> <skill> <env> <agent: claude|codex|other> <path of the agent's command>
#   launch.sh <job> <skill> <env> prepare     only get the tools and ./do ready; the sentence to paste is in run/say.txt
#   <skill> the skill folder that came with the app, only read from
# Exit code 7: another window is already on this job; nothing was touched.
#   <env>   where the skill's own Python environment lives (made on first use, shared by all jobs)
# Leaves in <job>/run/: agent.json while it runs, exit.json when it ended.  If agent.json's pid is gone and
# there is no exit.json, the window was closed.  turn.json is how the agent's last turn began or ended (see below), do.at
# when ./do was last used and as which process.
set -u
JOB=$(cd "$1" && pwd) || exit 2
SKILL=$(cd "$2" && pwd) || exit 2
ENV_DIR=$3; AGENT=$4; BIN=${5:-}
# The agent can write in this folder, and one in a sandbox nowhere else: what is written here never goes through a link it left
[ -L "$JOB/run" ] && { echo "任务文件夹里的 run 不是普通文件夹，没有启动。"; exit 2; }
mkdir -p "$JOB/run"; cd "$JOB" || exit 2
# One agent per job.  The check on the command's name guards against a pid that was given to something else.
old=$(sed -n 's/.*"pid": \([0-9]*\).*/\1/p' run/agent.json 2>/dev/null)
if [ -n "$old" ] && [ "$old" != $$ ]; then
  case "$(ps -o args= -p "$old" 2>/dev/null)" in
    *launch.sh*) echo "这个任务已经在另一个终端窗口里跑了（pid ${old}）。要重新开始，先关掉那个窗口。"; exit 7 ;;
  esac
fi
rm -f run/exit.json run/exit.json.tmp run/agent.json.tmp run/setup.log run/say.txt do.tmp
stamp() { date -u +%Y-%m-%dT%H:%M:%SZ; }
ended() { # code reason
  [ -L run ] && return
  rm -f run/exit.json.tmp run/exit.json
  printf '{"code": %s, "reason": "%s", "at": "%s"}\n' "$1" "$2" "$(stamp)" > run/exit.json.tmp && mv run/exit.json.tmp run/exit.json
  rm -f run/agent.json
}
if [ "$AGENT" != prepare ]; then
  rm -f run/agent.json
  printf '{"pid": %s, "agent": "%s", "started_at": "%s"}\n' $$ "$AGENT" "$(stamp)" > run/agent.json.tmp && mv run/agent.json.tmp run/agent.json
fi

# 1. The skill's tools, before the agent starts: an agent's sandbox may have no network and no write access here
if [ ! -x "$ENV_DIR/bin/python3" ]; then echo "第一次用，先准备工具，要几分钟…"; fi
sh "$SKILL/scripts/setup.sh" --env "$ENV_DIR" > run/setup.log 2>&1
code=$?
if [ $code -ne 0 ] || [ ! -x "$ENV_DIR/bin/python3" ]; then
  tail -5 run/setup.log; echo "工具没装好，详细记录在 $JOB/run/setup.log"
  ended "$code" setup_failed; exit 1
fi

# The skill's scripts an agent may run, by name.  A new one has to be added here (JOB-FORMAT.md lists them too).
SCRIPTS="job gen_image make_prompt show check_grid redraw walk_step check_walk build check_pack review"

# 2. ./do <script> …  runs one of the skill's scripts.  One short command without spaces in its path, so the
#    agent's permission rule can be exactly that and nothing wider.
cat > do.tmp <<DO
#!/bin/sh
# ./do <script> [arguments]: run a script of the skill, from the job folder
cd "\$(dirname "\$0")" || exit 2
s=\${1:-}; [ \$# -gt 0 ] && shift
case " $SCRIPTS " in *" \$s "*) ;; *) echo "not one of the scripts for a job: \$s (there are: $SCRIPTS)" >&2; exit 2 ;; esac
[ -f "$SKILL/scripts/\$s.py" ] || { echo "no such script: \$s" >&2; exit 2; }
export PYTHONDONTWRITEBYTECODE=1 PATH="$ENV_DIR/bin:\$PATH"
[ -f "$ENV_DIR/env.sh" ] && . "$ENV_DIR/env.sh"
[ -d run ] && printf '%s %s\n' \$\$ "\$s" 2>/dev/null > run/do.at
[ "\$s" = job ] && set -- . "\$@"
exec "$ENV_DIR/bin/python3" "$SKILL/scripts/\$s.py" "\$@"
DO
chmod +x do.tmp && rm -f do && mv do.tmp do

# 3. The agent, with the person watching.  It uses their login; whether to trust the folder is theirs to answer.
#    claude: allowed without asking are the scripts above, each by its name, writing in work/ and review/, and starting one
#    kind of second agent: "reviewer", which did not make the pet, has no commands at all, and can only look and fill in the
#    form in review/ (it gets no more rights than the first one).  codex: its own sandbox; if it cannot start a second
#    agent there, the skill reviews by itself and the app says so.
SAY="Read $SKILL/SKILL.md and do the job in this folder ($JOB) as its section 'Job folder mode' says. Start with: ./do job start"
printf '%s\n' "$SAY" > run/say.txt
[ "$AGENT" = prepare ] && exit 0
REVIEWER='{"reviewer": {"description": "Looks at a finished desktop pet with fresh eyes and fills in the review form. For the last look at a build, and again, as a new one, when a second look is asked for.", "prompt": "You review a finished desktop pet that somebody else made. Look at every picture you are told to look at, in the way you are told to, and fill in the forms you are told to fill in. You change nothing else. If you cannot see something, say so; never guess that it is fine.", "tools": ["Read", "Glob", "Edit", "Write"]}}'
# What it may ask first is the person's to answer, never ours.  A new folder is always unknown to Claude Code, and there the
# first choice, the one a plain Return takes, is "No, exit".
case "$AGENT" in
  claude) echo "Claude Code 会先问要不要信任这个文件夹（Trust this folder?）。它是蹲蹲刚为这次制作建的，里面是你的照片和制作要求。"
          echo "同意就用方向键选到 “Yes, I trust this folder” 再按回车。直接按回车是退出，就不会开始做。" ;;
  codex)  echo "Codex 如果先问了什么，回答完它才会开始做。" ;;
esac
# The agent stays open when its turn is over, job done or not: out of quota, logged out, or it simply stopped.  So it keeps
# run/turn.json itself.  claude: hooks for this one session, beside the person's own; no file of theirs is touched.  codex: its
# notify command, which is not run when a turn ends in an error.  A helper that it sent out (the reviewer) ending its turn is
# no news here: claude says agent_id then, codex leaves out client (older ones never have it, so there only the first turn,
# the one with our sentence, is kept).  Both write outside the agent's sandbox into a folder it can write to: never through
# a link that is already there, hence -L, set -C and rm.
rm -f run/turn.json; export DUNDUN_RUN="$JOB/run"
quoted() { printf '%s' "$1" | sed 's/[\\"]/\\&/g'; }      # for a string in JSON or TOML
hooks() { # event...: for claude --settings
  k=$(quoted '[ ! -L "$DUNDUN_RUN" ] && cd "$DUNDUN_RUN" && set -C && t=$(cat) && case $t in *\"agent_id\":*) ;; *) printf %s "$t" > turn.$$ && rm -f turn.json && mv turn.$$ turn.json ;; esac || :'); s=
  for e in "$@"; do s="$s${s:+, }\"$e\": [{\"hooks\": [{\"type\": \"command\", \"command\": \"$k\", \"timeout\": 5}]}]"; done
  printf '{"hooks": {%s}}' "$s"
}
case "$AGENT" in
  claude)
    # Not --add-dir for the skill: since 2.1.326 that is a second folder to be asked about, at every start.  Being allowed to
    # read it is enough.  ./work is counted from wherever the agent has gone with cd, so the same two folders again by their
    # full path (//…)
    set -- "$SAY" --agents "$REVIEWER"
    # What is not allowed below is refused at once instead of asked: nobody sits at the terminal for hours, and the agent
    # finds another way.  It gives no right more.  Older versions do not know the word.
    "$BIN" --help 2>/dev/null | grep -q dontAsk && set -- "$@" --permission-mode dontAsk
    # It stops to complain about a hook name that it does not know, so it is only given what its version has
    v=$("$BIN" --version 2>/dev/null | awk -F '[. ]' 'NR == 1 {print $1 * 1000000 + $2 * 1000 + $3}')
    if [ "${v:-0}" -ge 2001335 ]; then set -- "$@" --settings "$(hooks UserPromptSubmit Stop StopFailure Interrupt)"
    elif [ "${v:-0}" -ge 2001101 ]; then set -- "$@" --settings "$(hooks UserPromptSubmit Stop StopFailure)"; fi
    set -- "$@" --allowedTools
    for s in $SCRIPTS; do set -- "$@" "Bash(./do $s *)"; done
    "$BIN" "$@" "Agent(reviewer)" "Read(/$SKILL/**)" "Edit(./work/**)" "Edit(./review/**)" "Edit(/$JOB/work/**)" "Edit(/$JOB/review/**)" ;;
  codex)
    set -- -C "$JOB" -s workspace-write
    "$BIN" --help 2>/dev/null | grep -q -e --ask-for-approval && set -- "$@" -a never      # the same: refused, not asked
    set -- "$@" -c "notify=[\"/bin/sh\", \"-c\", \"$(quoted 'case $2 in *\"client\":*|*"\"input-messages\":[\"Read "*) [ ! -L "$1" ] && cd "$1" && set -C && printf %s "$2" > turn.$$ && rm -f turn.json && mv turn.$$ turn.json ;; esac || :')\", \"sh\", \"$(quoted "$JOB/run")\"]"
    "$BIN" "$@" "$SAY" ;;
  *)      "$BIN" "$SAY" ;;
esac
ended $? agent_ended
