#!/usr/bin/env bash
#
# Claude Code hook: shows in the tmux window list what a main session is doing.
# Window option @cc_state is busy (working) or wait (waiting on you); .tmux.conf
# window-status-format draws it: busy = the ':' after the number blinks bold
# yellow/gray each second; wait = bold yellow number and ':', the ':' flashing
# fast for the first seconds. Registered in .claude/settings.json without
# onFailure, and it always exits 0 with no output on any error: it never
# blocks anything.
#
#   tmux-waiting.sh busy     UserPromptSubmit
#   tmux-waiting.sh resume   PostToolUse: wait -> busy (a permission prompt was answered)
#   tmux-waiting.sh wait     Stop, Notification (reply done, or input/permission needed)
#   tmux-waiting.sh clear    SessionEnd
#   tmux-waiting.sh sweep    tmux hooks in .tmux.conf (a pane or window went away)
#   tmux-waiting.sh flash <window-id> <secs> <tick>   the flash ticker (internal)
#
# - Quiet no-op outside tmux ($TMUX / $TMUX_PANE unset) or without tmux. No jq:
#   session_id is matched straight out of the hook JSON.
# - busy and wait act only for the main session: the pid whose
#   $root/sessions/<pid>.json carries this session_id (root = CLAUDE_CONFIG_DIR
#   or ~/.claude); teammates have no such file. Same rule as teammate-sweep.sh,
#   duplicated here (it needs jq there, a grep here).
# - State lives in tmux: pane option @cc_state_pane on the session's pane, and
#   the window's @cc_state (what the formats read) derived from its panes, wait
#   winning over busy. resume and clear act only when their own pane is marked
#   (resume: marked wait), so they skip the main-session check, a teammate in a
#   split of the lead's window can't touch the lead's state, and SessionEnd
#   works even if the sessions file is already gone.
# - resume runs on every tool call: the input is drained unread and it is one
#   tmux call unless the pane is waiting.
# - Recount (after every change, and sweep): one list-panes over the server sets
#   each window's @cc_state from its panes, and status-interval to 1 (for the
#   busy blink) while any pane is marked or runs a job (@cmd_state job, see
#   .tmux.conf: its ':' blinks too), unset once none does.
#   sweep [pane-id] skips that pane (pane-exited runs while it is still listed).
#   .tmux.conf calls sweep 5 s into a command, cmd-watch.sh after it finishes.
# - Flash: when a window's @cc_state turns wait (not when it already was), a
#   ticker starts through `tmux run-shell -b`, so it belongs to the tmux server,
#   not to Claude's hook, and the hook returns at once. It toggles window option
#   @cc_flash 1/0 every TMUX_WAITING_FLASH_TICK s (default 0.12) and redraws
#   every client's status line, for TMUX_WAITING_FLASH_SECS s (default 10), then
#   unsets @cc_flash. One per window: its pid is in @cc_flash_pid, a live one
#   means no new start, and a ticker that finds another pid there quits. It also
#   stops at once when the window leaves wait or goes away.
# - Not covered: a Claude killed without SessionEnd (kill -9) inside a shell
#   that lives on keeps its mark until the pane or window closes.
#
# Cases it must keep getting right: tmux-waiting.test.sh.

set -u
exec 2>/dev/null
trap 'exit 0' EXIT

mode="${1:-}"
command -v tmux >/dev/null || { cat >/dev/null; exit 0; }
[[ -n "${TMUX:-}" ]] || { cat >/dev/null; exit 0; }

# Start the flash ticker for a window unless a live one runs.
flash_start() { # <window id>
  local pid self secs="${TMUX_WAITING_FLASH_SECS:-10}" tick="${TMUX_WAITING_FLASH_TICK:-0.12}"
  [[ "$secs" =~ ^[0-9]+$ && "$tick" =~ ^[0-9]*\.?[0-9]+$ ]] || return
  pid="$(tmux show -wv -t "$1" @cc_flash_pid)"
  [[ "$pid" =~ ^[0-9]+$ ]] && kill -0 "$pid" && return
  self="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)/${BASH_SOURCE[0]##*/}"
  # run-shell expands formats and runs sh: no quote or '#' in what it is given
  [[ "$self$BASH" != *[\'#]* ]] || return
  tmux run-shell -b "exec '$BASH' '$self' flash '$1' $secs $tick </dev/null >/dev/null 2>&1"
}

# Set every window's @cc_state from its panes; status-interval 1 while any pane
# is marked or runs a job, unset when none does.
recount() { # [pane id to ignore]
  local skip="${1:-}" rows w p mark flag kind want any="" busy=" " wait=" " seen=" "
  rows="$(tmux list-panes -a -F '#{window_id}:#{pane_id}:#{@cc_state_pane}:#{@cc_state}:#{E:@cmd_state}')" || return
  while IFS=: read -r w p mark flag kind; do
    [[ "$p" == "$skip" ]] && continue
    [[ "$kind" == job ]] && any=1
    case "$mark" in
      wait) wait+="$w " any=1 ;;
      busy) busy+="$w " any=1 ;;
    esac
  done <<<"$rows"
  while IFS=: read -r w p mark flag kind; do
    [[ "$seen" == *" $w "* ]] && continue
    seen+="$w "
    want=""
    if [[ "$wait" == *" $w "* ]]; then want=wait; elif [[ "$busy" == *" $w "* ]]; then want=busy; fi
    [[ "$flag" == "$want" ]] && continue
    if [[ -n "$want" ]]; then tmux set -w -t "$w" @cc_state "$want"; else tmux set -wu -t "$w" @cc_state; fi
    [[ "$want" == wait ]] && flash_start "$w"
  done <<<"$rows"
  if [[ -n "$any" ]]; then tmux set -g status-interval 1; else tmux set -gu status-interval; fi
}

# redraw: tmux arguments that refresh every client's status line.
redraw_args() {
  local c
  redraw=()
  while IFS= read -r c; do
    [[ -n "$c" ]] && redraw+=(";" refresh-client -S -t "$c")
  done < <(tmux list-clients -F '#{client_name}')
}

# The flash ticker; see the header. Releasing @cc_flash_pid races a new wait
# whose start saw this ticker still alive and skipped: so a ticker that left
# early (not on time) looks once more after releasing, and takes over again if
# the window is back in wait with no ticker.
flash() { # <window id> <secs> <tick>
  local w="$1" secs="$2" tick="$3" end v cur early redraw=()
  [[ "$w" =~ ^@[0-9]+$ && "$secs" =~ ^[0-9]+$ && "$tick" =~ ^[0-9]*\.?[0-9]+$ ]] || return
  while :; do
    tmux set -w -t "$w" @cc_flash_pid "$$" || return
    end=$((SECONDS + secs)) v=1 early=""
    while ((SECONDS < end)); do
      cur="$(tmux display -p -t "$w" '#{@cc_state}:#{@cc_flash_pid}')" || return
      [[ "$cur" == "wait:$$" ]] || { early=1; break; }
      redraw_args
      tmux set -w -t "$w" @cc_flash "$v" ${redraw[@]+"${redraw[@]}"} || return
      v=$((1 - v))
      sleep "$tick"
    done
    [[ "$(tmux show -wv -t "$w" @cc_flash_pid)" == "$$" ]] || return
    redraw_args
    tmux set -wu -t "$w" @cc_flash ";" set -wu -t "$w" @cc_flash_pid ${redraw[@]+"${redraw[@]}"} || return
    [[ -n "$early" && "$(tmux display -p -t "$w" '#{@cc_state}:#{@cc_flash_pid}')" == "wait:" ]] || return
  done
}

case "$mode" in
  flash)
    flash "${2:-}" "${3:-}" "${4:-}"
    exit 0
    ;;
  sweep)
    skip="${2:-}"
    [[ -z "$skip" || "$skip" =~ ^%[0-9]+$ ]] || exit 0
    recount "$skip"
    exit 0
    ;;
  busy | resume | wait | clear) ;;
  *) exit 0 ;;
esac

pane="${TMUX_PANE:-}"
[[ "$pane" =~ ^%[0-9]+$ ]] || { cat >/dev/null; exit 0; }

if [[ "$mode" == resume || "$mode" == clear ]]; then
  cat >/dev/null
  mark="$(tmux show -pv -t "$pane" @cc_state_pane)"
  if [[ "$mode" == resume ]]; then
    [[ "$mark" == wait ]] || exit 0
    tmux set -p -t "$pane" @cc_state_pane busy
  else
    [[ -n "$mark" ]] || exit 0
    tmux set -pu -t "$pane" @cc_state_pane
  fi
  recount
  exit 0
fi

input="$(cat)" || exit 0
re='"session_id"[[:space:]]*:[[:space:]]*"([A-Za-z0-9._-]+)"'
[[ "$input" =~ $re ]] || exit 0
sid="${BASH_REMATCH[1]}"
root="${CLAUDE_CONFIG_DIR:-$HOME/.claude}"
grep -qlE "\"sessionId\"[[:space:]]*:[[:space:]]*\"${sid//./\\.}\"" "$root"/sessions/[0-9]*.json || exit 0

tmux set -p -t "$pane" @cc_state_pane "$mode"
recount
