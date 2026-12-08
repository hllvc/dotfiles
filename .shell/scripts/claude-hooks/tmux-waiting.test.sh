#!/usr/bin/env bash
#
# Runs the scenarios in tmux-waiting.cases through the hook the way Claude Code
# does (the hook payload on stdin, $TMUX and $TMUX_PANE of the pane it runs in,
# sessions on disk), then checks the window formats in .tmux.conf and that the
# hook stays silent and exits 0 when things break. Each scenario gets its own
# throwaway tmux server (-L ccwait-test-<pid>, -f /dev/null), killed and its
# socket removed on exit; CLAUDE_CONFIG_DIR is a temp dir. The tmux server you
# run it from is never addressed. Needs tmux.
#
#   tmux-waiting.test.sh

set -u

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
hook="$here/tmux-waiting.sh"
conf="$here/../../../.tmux.conf"
tmp="$(mktemp -d)"
srv="ccwait-test-$$"
sock=""
cleanup() {
  [[ -n "$sock" ]] && { tmux -L "$srv" kill-server; rm -f "$sock"; }
  rm -rf "$tmp"
}
trap cleanup EXIT
command -v tmux >/dev/null || { echo "tmux not found in PATH"; exit 1; }
unset TMUX TMUX_PANE
mkdir -p "$tmp/cfg/sessions"
printf '{"pid":4242,"sessionId":"lead-1","cwd":"/tmp","version":"9.8.7"}\n' >"$tmp/cfg/sessions/4242.json"
declare -i pass=0 fail=0 n=0
panes="" fsecs=30 ftick=0.05 tpid=""

check() { # <ok?> <description>
  if [[ "$1" == 1 ]]; then pass+=1; else fail+=1; printf 'FAIL  %s\n' "$2"; fi
}

t() { tmux -L "$srv" "$@"; }

session() { # a fresh server: window 0 (a), window 1 (b, c), window 2 (d)
  [[ -n "$sock" ]] && t kill-server
  t -f /dev/null new -d -s s -x 80 -y 10
  sock="$(t display -p '#{socket_path}')"
  t neww -d -t s:1 \; split-window -d -t s:1 \; neww -d -t s:2
  panes="$(t list-panes -a -F '#{window_index}.#{pane_index} #{pane_id}' |
    awk '{ split("a b c d", l); print l[NR] "=" $2 }')"
}

pane_id() { # <letter>
  local kv
  for kv in $panes; do [[ "${kv%%=*}" == "$1" ]] && { printf '%s' "${kv#*=}"; return; }; done
}

hook() { # <mode> <pane id> <session id> [args ...]
  printf '{"session_id":"%s","transcript_path":"/tmp/x.jsonl","cwd":"/tmp","hook_event_name":"Stop"}\n' "$3" |
    env TMUX="$sock,1,0" TMUX_PANE="$2" CLAUDE_CONFIG_DIR="$tmp/cfg" \
      TMUX_WAITING_FLASH_SECS="$fsecs" TMUX_WAITING_FLASH_TICK="$ftick" "$BASH" "$hook" "$1" "${@:4}"
}

# The flash ticker of a pane's window: "<pid>:<@cc_flash>", empty fields when unset.
ticker_of() { # <pane id>
  t display -p -t "$1" '#{@cc_flash_pid}:#{@cc_flash}'
}

# Poll up to ~2 s (the ticker starts and stops asynchronously).
ticker_is() { # <pane id> <running|same|none>; leaves what it saw in $got
  local i pid
  for i in $(seq 40); do
    got="$(ticker_of "$1")" pid="${got%%:*}"
    case "$2" in
      running) [[ "$pid" =~ ^[0-9]+$ ]] && kill -0 "$pid" 2>/dev/null && { tpid="$pid"; return 0; } ;;
      same) [[ "$pid" == "$tpid" ]] && kill -0 "$pid" 2>/dev/null && return 0 ;;
      none) [[ "$got" == : ]] && { [[ -z "$tpid" ]] || ! kill -0 "$tpid" 2>/dev/null; } && return 0 ;;
    esac
    sleep 0.05
  done
  return 1
}

exited() { # the recorded ticker pid is gone within ~2 s
  local i
  for i in $(seq 40); do kill -0 "$tpid" 2>/dev/null || return 0; sleep 0.05; done
  return 1
}

run() { # <command ...>: must exit 0 with no output
  local out rc
  out="$("$@")"; rc=$?
  [[ -z "$out" && $rc == 0 ]] && check 1 || check 0 "session $n: $line -> exit $rc, output: $out"
}

while IFS= read -r line; do
  [[ -z "$line" || "$line" == \#* ]] && continue
  read -r verb a b <<<"$line"
  case "$verb" in
    session) n+=1 fsecs=30 ftick=0.05 tpid=""; session ;;
    flash) fsecs="$a" ftick="$b" ;;
    pause) sleep "$a" ;;
    exited) exited && check 1 || check 0 "session $n: ticker $tpid still running" ;;
    single)
      sleep 0.2
      wid="$(t display -p -t "$(pane_id "$a")" '#{window_id}')"
      cnt="$(ps -axo args= | awk -v k="$hook flash $wid " 'index($0, k) && $1 != "grep" && $1 != "awk"' | wc -l | tr -d ' ')"
      [[ "$cnt" == 1 ]] && check 1 || check 0 "session $n: $cnt tickers for window $wid"
      ;;
    ticker)
      want="${line##* :: }"
      ticker_is "$(pane_id "$a")" "$want" && check 1 ||
        check 0 "session $n: $line -> pid:flash is $got (recorded pid ${tpid:-none})"
      ;;
    toggles)
      seen=" "
      for i in $(seq 30); do seen+="$(ticker_of "$(pane_id "$a")" | cut -d: -f2) "; sleep 0.02; done
      [[ "$seen" == *" 0 "* && "$seen" == *" 1 "* ]] && check 1 || check 0 "session $n: @cc_flash did not toggle:$seen"
      ;;
    busy | resume | wait | clear)
      sid=lead-1
      [[ "${b:-}" == mate ]] && sid=mate-1
      run hook "$verb" "$(pane_id "$a")" "$sid"
      ;;
    sweep) run env TMUX="$sock,1,0" "$BASH" "$hook" sweep ${a:+"$(pane_id "$a")"} </dev/null ;;
    kill) t kill-pane -t "$(pane_id "$a")" ;;
    interval) t set -g status-interval "$a" ;;
    want)
      read -r _ _ wins ival <<<"$line"
      got="$(t list-windows -F '#{?@cc_state,#{@cc_state},-}' | paste -sd, -) $(t display -p '#{status-interval}')"
      [[ "$got" == "$wins $ival" ]] && check 1 || check 0 "session $n: want $wins $ival, got $got"
      ;;
    *) check 0 "bad case line: $line" ;;
  esac
done <"$here/tmux-waiting.cases"

# Formats: with no state, the .tmux.conf formats render exactly as the ones
# before @cc_state did (plain, marked, zoomed, current); busy puts one of its two
# ':' styles after the plain number (which one shows when is checked by eye:
# display-message expands %S fewer times than the status line does); wait is a
# bold yellow number and ':', the ':' normal weight while @cc_flash is 1.
n+=1
session
old_fmt='#{?#{==:#{window_marked_flag},1},#[fg=white]#I:#[fg=blue],#I:}#{?#{==:#{window_zoomed_flag},1},#[underscore],}#W'
old_cur='#I:#{?#{==:#{window_zoomed_flag},1},#[underscore],}#[bold]#W'
grep -E '^set -g window-status-(current-)?format ' "$conf" >"$tmp/formats.conf"
if [[ "$(wc -l <"$tmp/formats.conf")" -eq 2 ]] && t source-file "$tmp/formats.conf"; then
  t select-pane -m -t s:2 \; resize-pane -Z -t "$(pane_id b)"
  for w in 0 1 2; do
    [[ "$(t display -p -t "s:$w" '#{E:window-status-format}')" == "$(t display -p -t "s:$w" "$old_fmt")" ]] &&
      check 1 || check 0 "window-status-format, window $w with no state: differs from before"
    [[ "$(t display -p -t "s:$w" '#{E:window-status-current-format}')" == "$(t display -p -t "s:$w" "$old_cur")" ]] &&
      check 1 || check 0 "window-status-current-format, window $w with no state: differs from before"
  done
  for f in window-status-format window-status-current-format; do
    t set -w -t s:1 @cc_state busy
    got="$(t display -p -t s:1 "#{E:$f}")"
    [[ "$got" == '1#[fg=yellow,bold]:#[nobold]#[default]'* || "$got" == '1#[fg=brightblack,nobold]:#[default]'* ]] &&
      check 1 || check 0 "$f, window 1 busy: $got"
    t set -w -t s:1 @cc_state wait
    got="$(t display -p -t s:1 "#{E:$f}")"
    [[ "$got" == '#[fg=yellow,bold]1:#[default]'* ]] &&
      check 1 || check 0 "$f, window 1 wait: $got"
    t set -w -t s:1 @cc_flash 1
    got="$(t display -p -t s:1 "#{E:$f}")"
    [[ "$got" == '#[fg=yellow,bold]1#[fg=yellow,nobold]:#[default]'* ]] &&
      check 1 || check 0 "$f, window 1 wait, flash on: $got"
    t set -wu -t s:1 @cc_flash
  done
else
  check 0 "formats: two window-status format lines not found or not loadable in $conf"
fi

# Failure modes: always exit 0 with no output, and nothing changes.
n+=1
session
quiet() { # <description> <command...>
  local out rc
  out="$("${@:2}")"; rc=$?
  [[ -z "$out" && $rc == 0 ]] && check 1 || check 0 "$1: exit $rc, output: $out"
}
pa="$(pane_id a)"
quiet "not in tmux" "$BASH" -c 'echo "{\"session_id\":\"lead-1\"}" | CLAUDE_CONFIG_DIR="$2" TMUX_PANE="$3" "$BASH" "$1" wait' _ "$hook" "$tmp/cfg" "$pa"
quiet "no TMUX_PANE" "$BASH" -c 'echo "{\"session_id\":\"lead-1\"}" | CLAUDE_CONFIG_DIR="$2" TMUX="$3" "$BASH" "$1" wait' _ "$hook" "$tmp/cfg" "$sock,1,0"
quiet "tmux missing" "$BASH" -c 'echo "{\"session_id\":\"lead-1\"}" | PATH=/nonexistent CLAUDE_CONFIG_DIR="$2" TMUX="$3" TMUX_PANE="$4" "$5" "$1" wait' _ "$hook" "$tmp/cfg" "$sock,1,0" "$pa" "$BASH"
quiet "dead server" "$BASH" -c 'echo "{\"session_id\":\"lead-1\"}" | CLAUDE_CONFIG_DIR="$2" TMUX="$3" TMUX_PANE="$4" "$BASH" "$1" wait' _ "$hook" "$tmp/cfg" "$tmp/nosock,1,0" "$pa"
quiet "garbage input" "$BASH" -c 'echo "not json {" | CLAUDE_CONFIG_DIR="$2" TMUX="$3" TMUX_PANE="$4" "$BASH" "$1" wait' _ "$hook" "$tmp/cfg" "$sock,1,0" "$pa"
quiet "empty input" "$BASH" -c 'CLAUDE_CONFIG_DIR="$2" TMUX="$3" TMUX_PANE="$4" "$BASH" "$1" wait </dev/null' _ "$hook" "$tmp/cfg" "$sock,1,0" "$pa"
quiet "bad session id" hook wait "$pa" '../lead-1'
quiet "session id as a prefix" hook wait "$pa" 'lead'
quiet "bad pane id" hook wait 'a;b' lead-1
quiet "bad sweep pane" env TMUX="$sock,1,0" "$BASH" "$hook" sweep 'x y' </dev/null
quiet "no mode" env TMUX="$sock,1,0" TMUX_PANE="$pa" "$BASH" "$hook" </dev/null
quiet "unknown mode" hook toggle "$pa" lead-1
quiet "no sessions dir" env CLAUDE_CONFIG_DIR="$tmp/none" TMUX="$sock,1,0" TMUX_PANE="$pa" "$BASH" -c 'echo "{\"session_id\":\"lead-1\"}" | "$BASH" "$1" wait' _ "$hook"
# resume runs on every tool call: a 1 MB PostToolUse payload is drained, fast.
to=()
[[ -x /usr/bin/timeout ]] && to=(/usr/bin/timeout -k 2 5)
quiet "1 MB payload to resume" "$BASH" -c 'head -c 1000000 /dev/zero | tr "\0" x | TMUX="$2" TMUX_PANE="$3" "${@:4}" "$BASH" "$1" resume' _ "$hook" "$sock,1,0" "$pa" ${to[@]+"${to[@]}"}
got="$(t list-windows -F '#{?@cc_state,#{@cc_state},-}' | paste -sd, -) $(t display -p '#{status-interval}')"
[[ "$got" == "-,-,- 15" ]] && check 1 || check 0 "failure modes changed state: $got"

printf '%d passed, %d failed\n' "$pass" "$fail"
((fail == 0))
