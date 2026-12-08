#!/usr/bin/env bash
#
# tmux pane-command-finished hook (.tmux.conf): a command that was still
# running 5 s after it started (pane option @cmd_ran = its process name)
# finished.
#
#   cmd-watch.sh finish <pane id> <window id> <exit status> <duration s> <name>
#
# The name is matched against @cmd_session_re / @cmd_server_re (.tmux.conf). A
# job (neither) that ran >= MIN_SECS, or a server that exited non-zero, in a
# window no attached client is looking at: window option @cmd_result = ok|fail
# (green/red number in the window list, cleared by the visit hooks in
# .tmux.conf) and BELLS bells, BELL_GAP s apart, on every attached client's tty,
# in the background. Then @cmd_ran is unset and status-interval recounted by
# tmux-waiting.sh (the one place that decides it). With CMD_WATCH_BELL_LOG set
# (tmux global environment) the bell writes the tty name there instead (tests).
# Quiet and exit 0 on any error.

MIN_SECS=30
BELLS=3
BELL_GAP=0.8

set -u
exec 2>/dev/null
trap 'exit 0' EXIT

[[ "${1:-}" == finish && $# -ge 6 ]] || exit 0
pane="$2" win="$3" rc="$4" secs="$5" name="${*:6}"
[[ "$pane" =~ ^%[0-9]+$ && "$win" =~ ^@[0-9]+$ ]] || exit 0
[[ "$rc" =~ ^[0-9]+$ ]] || rc=0
[[ "$secs" =~ ^[0-9]+$ ]] || secs=0
command -v tmux >/dev/null || exit 0

ring() { # <tty>
  local i
  for ((i = 0; i < BELLS; i++)); do
    ((i)) && sleep "$BELL_GAP"
    if [[ -n "${CMD_WATCH_BELL_LOG:-}" ]]; then echo "$1" >>"$CMD_WATCH_BELL_LOG"; else printf '\a' >"$1"; fi
  done
}

tmux set -pu -t "$pane" @cmd_ran
session_re="$(tmux show -gv @cmd_session_re)" server_re="$(tmux show -gv @cmd_server_re)"
kind=job
if [[ -n "$session_re" && "$name" =~ $session_re ]]; then kind=session
elif [[ -n "$server_re" && "$name" =~ $server_re ]]; then kind=server
fi

if [[ ("$kind" == job && "$secs" -ge "$MIN_SECS") || ("$kind" == server && "$rc" != 0) ]] &&
  ! tmux list-clients -F '#{window_id}' | grep -qx "$win"; then
  result=ok
  [[ "$rc" != 0 ]] && result=fail
  tmux set -w -t "$win" @cmd_result "$result"
  while IFS= read -r tty; do
    [[ "$tty" == /dev/* ]] && { ring "$tty" </dev/null >/dev/null & }
  done < <(tmux list-clients -F '#{client_tty}')
fi

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
"$BASH" "$here/../claude-hooks/tmux-waiting.sh" sweep </dev/null
