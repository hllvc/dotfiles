# shellcheck shell=bash
# Shared by the tmux plugin verify scripts (extrakto, tmux-fzf-url,
# tmux-suspend, tpm); sourced, never run. Lives under lib/ so dotctl doesn't
# take it for a tool.
#
# Starts a throwaway tmux server, verify-<name>, on the repo's .tmux.conf (run
# from the repo root), so the plugins load exactly as they do for real. Its
# pane runs `sleep`, not a shell; resurrect/continuum state and pane env
# snapshots go to a temp dir (XDG_DATA_HOME, TMUX_PANE_ENV_DIR), so nothing
# can be restored into it or saved from it. On exit the server is killed and
# its socket, temp dir and any verify-<name> leftovers removed. No live server
# is touched: every call names its socket with -L, and TMUX is unset (and
# TMUX_PLUGIN_MANAGER_PATH, which a shell inside tmux inherits). tpm
# itself reads the @plugin list from ~/.tmux.conf (the stowed repo file), not
# from -f.
#
# Reporting follows claude-code.sh: exit 0 verified ($ok_reason, set by the
# script), anything else failed; first line the reason, detail lines after.
# None of these checks needs real use, so nothing is ever pending.
#
#   fail <reason> [detail...]   record a failure
#   finish                      print and exit
#   vt_start <name>         start; fails (reason) and finishes if it can't
#   vt ...                  tmux against that server
#   vt_bind <table> <key>   the key's list-keys line, empty if unbound
#   vt_note <key>           the prefix key's note, empty if none
#   vt_path <bind line>     first absolute path in the command, quotes stripped

vt_sock="" vt_tmp="" vt_socket_path="" ok_reason="verified"
fails=() notes=()
fail() { fails+=("$1"); shift; for d in "$@"; do notes+=("  $d"); done; }

finish() {
  if ((${#fails[@]})); then
    printf '%s\n' "${fails[0]}"
    for r in "${fails[@]:1}"; do printf '  also: %s\n' "$r"; done
    ((${#notes[@]})) && printf '%s\n' "${notes[@]}"
    exit 1
  fi
  echo "$ok_reason"
  exit 0
}

vt() { env -u TMUX -u TMUX_PLUGIN_MANAGER_PATH tmux -L "$vt_sock" "$@"; }

vt_cleanup() {
  [[ -n "$vt_sock" ]] || return 0
  vt kill-server 2>/dev/null
  [[ -n "$vt_socket_path" ]] && rm -f "$vt_socket_path"
  rm -f "${TMUX_TMPDIR:-/tmp}/tmux-$(id -u)/$vt_sock"
  rm -f "$HOME/.tmux/pane-env/$vt_sock"-*.env
  rm -rf "${XDG_DATA_HOME:-$HOME/.local/share}/tmux/resurrect/$vt_sock"
  [[ -n "$vt_tmp" ]] && rm -rf "$vt_tmp"
}

vt_start() {
  vt_sock="verify-$1"
  trap vt_cleanup EXIT
  command -v tmux >/dev/null || { fail "tmux not found"; finish; }
  [[ -f .tmux.conf ]] || { fail "cannot start tmux: .tmux.conf not found from the working directory"; finish; }
  vt_tmp="$(mktemp -d)" || { fail "cannot create a temp dir"; finish; }
  vt kill-server 2>/dev/null # a leftover from an interrupted run
  if ! env -u TMUX -u TMUX_PLUGIN_MANAGER_PATH XDG_DATA_HOME="$vt_tmp/data" TMUX_PANE_ENV_DIR="$vt_tmp/pane-env" \
    tmux -L "$vt_sock" -f "$PWD/.tmux.conf" new-session -d -s verify 'sleep 300' 2>"$vt_tmp/err"; then
    fail "cannot start a tmux server on .tmux.conf" "$(head -3 "$vt_tmp/err")"
    finish
  fi
  vt_socket_path="$(vt display-message -p '#{socket_path}' 2>/dev/null)"
  # The config's last bind (R, after tpm and the key scripts) carries a note
  # once everything above it ran.
  local i
  for ((i = 0; i < 50; i++)); do
    [[ "$(vt_note R)" == *★* ]] && return 0
    sleep 0.2
  done
  fail "tmux config did not finish loading within 10 s"
  finish
}

vt_bind() { vt list-keys -T "$1" -- "$2" 2>/dev/null | head -1; }

vt_note() { vt list-keys -N -T prefix -- "$1" 2>/dev/null | head -1; }

vt_path() { grep -oE '/[^] "'\''\\]+' <<<"$1" | head -1; }
