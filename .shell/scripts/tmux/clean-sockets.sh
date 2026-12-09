#!/usr/bin/env bash
#
# Pick tmux sockets in an fzf multi-select and remove them together with their
# tmux-resurrect backups (per-socket dirs, since @continuum-multiple-sockets 'on')
# and their pane env snapshots.
# A live server on a picked socket is killed first, without saving. The server
# this runs from is never offered. Bound to prefix+X via display-popup, and
# runnable directly (the `tclean` alias) in any terminal.
#
#   --dead  no picker, no prompt: remove dead sockets (no server) that have no
#           backup. Ones with a backup stay, so they can still be restored.
set -uo pipefail

sock_dir="${TMUX_TMPDIR:-$HOME/.tmux/sockets}/tmux-$(id -u)"
res_dir="${XDG_DATA_HOME:-$HOME/.local/share}/tmux/resurrect"
env_dir="${TMUX_PANE_ENV_DIR:-$HOME/.tmux/pane-env}"
current=""
[[ -n "${TMUX:-}" && "$(dirname "${TMUX%%,*}")" == "$sock_dir" ]] && current=$(basename "${TMUX%%,*}")

dead=""; [[ "${1:-}" == --dead ]] && dead=1
_pause() { [[ -n "${TMUX:-}" && -z "$dead" ]] && { echo "(any key to close)"; read -rsn1; }; return 0; }

# Every socket file plus every backup dir, so orphaned backups show up too.
names=$(
  {
    for f in "$sock_dir"/*; do [[ -S "$f" ]] && basename "$f"; done
    for d in "$res_dir"/*/; do [[ -d "$d" ]] && basename "$d"; done
  } 2>/dev/null | sort -u
)

rows=""
for n in $names; do
  [[ "$n" == "$current" ]] && continue
  if [[ -S "$sock_dir/$n" ]]; then
    if sessions=$(tmux -S "$sock_dir/$n" list-sessions -F '#S' 2>/dev/null) && [[ -n "$sessions" ]]; then
      clients=$(tmux -S "$sock_dir/$n" list-clients 2>/dev/null | wc -l | tr -d ' ')
      state="LIVE $(echo "$sessions" | wc -l | tr -d ' ')s/${clients}c"
    else
      state="dead"
    fi
  else
    state="no-socket"
  fi
  backup="-"
  [[ -d "$res_dir/$n" ]] && backup=$(du -sh "$res_dir/$n" 2>/dev/null | cut -f1 | tr -d ' ')
  rows+=$(printf '%-20s %-12s backup:%s' "$n" "$state" "$backup")$'\n'
done

if [[ -n "$dead" ]]; then
  picked=$(printf '%s' "$rows" | awk '$2 == "dead" && $3 == "backup:-"')
  [[ -n "$picked" ]] || { echo "No dead sockets without a backup."; exit 0; }
  ok=y
fi

if [[ -z "$rows" ]]; then
  echo "Nothing to clean${current:+ (besides the current server, $current)}."
  _pause
  exit 0
fi

if [[ -z "${picked:-}" ]]; then
  picked=$(printf '%s' "$rows" | fzf --multi --prompt="clean> " \
    --header=$'TAB mark · ENTER remove marked (socket + backup) · ESC cancel\nLIVE = running server (s=sessions, c=clients), killed WITHOUT saving') || exit 0
fi
[[ -n "$picked" ]] || exit 0

if [[ -z "${ok:-}" ]]; then
  echo "Will remove:"
  echo "$picked" | sed 's/^/  /'
  read -rp "Proceed? (y/n) " ok
fi
[[ "$ok" == y ]] || exit 0

while read -r n state _; do
  [[ -n "$n" && "$n" != */* && "$n" != .* ]] || continue
  [[ "$state" == LIVE ]] && tmux -S "$sock_dir/$n" kill-server 2>/dev/null
  rm -f "$sock_dir/$n"
  rm -rf "${res_dir:?}/$n"
  # pane env snapshots (.shell/tmux-pane-env) are keyed <socket>-<pane>.env
  rm -f "$env_dir/$n-"*.env
  echo "removed $n"
done <<< "$picked"
_pause
