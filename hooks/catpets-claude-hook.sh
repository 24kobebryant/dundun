#!/bin/sh
# 猫咪桌宠的 Claude Code 钩子。用法：catpets-claude-hook.sh event|pretool|permission|stop
# 钩子输入（stdin 的 JSON）原样交给本机的桌宠应用（Unix 域套接字，不走网络）。
# 原则：应用没开、卡住、超时、出任何错，都不输出任何东西并以 0 退出，
# Claude Code 的行为和没装这个钩子时完全一样。只有应用明确回了内容才输出。
# 不带参数（老版本 Claude Code 不认 args 时会这样启动）：什么也不做。
[ -n "${1:-}" ] || exit 0
mode="$1"
SOCK="${CATPETS_SOCK:-$HOME/Library/Application Support/CatPets/catpets.sock}"
[ -S "$SOCK" ] || exit 0

post() { # post <路径> <总超时秒> [额外的 curl 参数…]
  _path="$1"; _max="$2"; shift 2
  curl -s --unix-socket "$SOCK" --connect-timeout 0.3 -m "$_max" -X POST "http://catpets$_path" "$@" \
    -H "Content-Type: application/json" \
    -H "X-Term-Bundle: ${__CFBundleIdentifier:-}" \
    -H "X-Term-Program: ${TERM_PROGRAM:-}" \
    --data-binary @- 2>/dev/null
}

# 父进程（Claude Code）是不是非交互的 claude -p / --print：看它的命令行里有没有单独的 -p 或 --print。
# 看不到父进程的命令行、或者没有这两个参数，一律当成交互式。
noninteractive() {
  case " $(ps -o args= -p "$PPID" 2>/dev/null) " in *" -p "*|*" --print "*) return 0 ;; esac
  return 1
}

case "$mode" in
  pretool)
    # 每次用工具前都会跑，必须快：平时只看“有人点了停止”的标记文件在不在，不在就立刻退出。
    [ -e "${SOCK%/*}/stop-pending" ] || exit 0
    out=$(post /pretool 1) || exit 0
    case "$out" in '{"continue":false'*) printf '%s\n' "$out" ;; esac
    ;;
  permission)
    # 非交互会话没有人等着点气泡：只报一下状态（不出“要你批准”的气泡），不等、不输出，
    # Claude Code 立刻按它自己的规则处理，和没装钩子时一样。
    if noninteractive; then
      post /event 1 -H "X-Noninteractive: 1" >/dev/null
      exit 0
    fi
    # 等用户在气泡里点批准或拒绝；终端里的确认框同时可用，谁先答算谁的。
    out=$(post /permission "${CATPETS_PERMISSION_WAIT:-620}") || exit 0
    case "$out" in '{"hookSpecificOutput":{"hookEventName":"PermissionRequest","decision":'*) printf '%s\n' "$out" ;; esac
    ;;
  stop)
    # 后台等用户在气泡里回复（asyncRewake）；有回复就以 2 退出把它交给 Claude。
    # claude -p（非交互）会等这个钩子结束才退出，而且回复也送不进去，所以非交互会话不等。
    noninteractive && exit 0
    out=$(post /stopwait "${CATPETS_REPLY_WAIT:-3500}") || exit 0
    [ -n "$out" ] || exit 0
    printf '%s\n' "$out" >&2
    exit 2
    ;;
  *)
    post /event 2 >/dev/null
    ;;
esac
exit 0
