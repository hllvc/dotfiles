#!/usr/bin/env bash
# Move this tmux client to another live tmux server (socket), in the same terminal
# window. The server you leave keeps running; only the client moves (detach-client -E).
#
#   switch-socket.sh <client_name>          fzf picker, most recently used first
#   switch-socket.sh <client_name> --last   jump to the previous socket (picker if none)
#
# Bound to prefix+G (picker, in a popup) and prefix+C-g (--last, via run-shell).
# Lists sockets in $TMUX_TMPDIR and /tmp (where a server started without
# TMUX_TMPDIR, e.g. from an SSH login, ends up). Switches made here are recorded
# most-recent-first in $XDG_STATE_HOME/tmux/socket-mru.

client="$1"
mode="${2:-}"
uid=$(id -u)
dirs=("${TMUX_TMPDIR:-$HOME/.tmux/sockets}/tmux-$uid" "/tmp/tmux-$uid")
mru="${XDG_STATE_HOME:-$HOME/.local/state}/tmux/socket-mru"
current="${TMUX%%,*}"

_live() { [[ -S "$1" ]] && [[ -n "$(tmux -S "$1" list-sessions -F x 2>/dev/null)" ]]; }

_switch() {
  mkdir -p "$(dirname "$mru")"
  { echo "$1"; echo "$current"; [[ -f "$mru" ]] && grep -vxF -e "$1" -e "$current" "$mru"; } \
    | head -50 > "$mru.tmp" && mv "$mru.tmp" "$mru"
  tmux detach-client -t "$client" -E "tmux -S '$1' attach"
}

if [[ "$mode" == --last ]]; then
  if [[ -f "$mru" ]]; then
    while read -r path; do
      [[ "$path" == "$current" ]] && continue
      _live "$path" && { _switch "$path"; exit 0; }
    done < "$mru"
  fi
  # No previous live socket: fall back to the picker.
  tmux display-popup -c "$client" -E -w60% -h50% "'$0' '$client'"
  exit 0
fi

# Live sockets, ordered: MRU first, then the rest by name.
declare -A seen
ordered=()
if [[ -f "$mru" ]]; then
  while read -r p; do [[ -n "$p" && -z "${seen[$p]:-}" ]] && seen[$p]=1 && ordered+=("$p"); done < "$mru"
fi
for d in "${dirs[@]}"; do
  for p in "$d"/*; do [[ -z "${seen[$p]:-}" ]] && seen[$p]=1 && ordered+=("$p"); done
done

rows=""
for p in "${ordered[@]}"; do
  [[ "$p" == "$current" ]] && continue
  _live "$p" || continue
  name=$(basename "$p")
  [[ "$p" == /tmp/* ]] && name+=" (tmp)"
  sessions=$(tmux -S "$p" list-sessions -F '#S')
  clients=$(tmux -S "$p" list-clients 2>/dev/null | wc -l | tr -d ' ')
  # Marker kept outside printf widths: ● is 3 bytes but 1 column.
  marker=" "; ((clients)) && marker="●"
  rows+=$(printf '%s\t%s %-18s %3s  %s' "$p" "$marker" "$name" "$(echo "$sessions" | wc -l | tr -d ' ')s" \
    "$(echo "$sessions" | paste -sd ' ' -)")$'\n'
done

if [[ -z "$rows" ]]; then
  echo "No other live tmux servers."
  read -rsn1
  exit 0
fi

target=$(printf '%s' "$rows" | fzf --delimiter=$'\t' --with-nth=2 --no-sort --layout=reverse \
  --prompt="socket> " --header="from: $(basename "$current")    ● has clients · Ns sessions · preview: * attached" \
  --preview="tmux -S {1} list-windows -a -F '#{?session_attached,*, } #{p16:#{=16:session_name}} #{p-2:window_index}  #{p18:#{=18:window_name}} #{pane_current_path}' | sed \"s|$HOME|~|\"" \
  --preview-window=down,60%,border-top) || exit 0

_switch "${target%%$'\t'*}"
