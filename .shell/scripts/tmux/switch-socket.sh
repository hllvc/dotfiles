#!/usr/bin/env bash
# tmux socket (server) picker, shared by the in-tmux keys and the `tt` launcher.
#
#   switch-socket.sh <client_name>          picker in a popup; moves this client in the
#                                           same window (detach-client -E)
#   switch-socket.sh <client_name> --last   back to the previous live socket (picker if none)
#   switch-socket.sh --tt                   picker outside tmux (tt.sh); attaches in place
#
# Bound to prefix+G (picker, in a popup) and prefix+C-g (--last, via run-shell).
#
# Rows, most recently used first: live servers, then servers that are down but have a
# tmux-resurrect backup (↻, started through tt.sh so continuum restores them). Lists
# $TMUX_TMPDIR and /tmp (a server started without TMUX_TMPDIR lands there).
#   enter   attach (server's last session)    ctrl-s  pick a session first
#   ctrl-x  kill the highlighted live server  new name + enter: start a new server
# Choices are recorded most-recent-first in $XDG_STATE_HOME/tmux/socket-mru.

self="${BASH_SOURCE[0]}"
uid=$(id -u)
sock_dir="${TMUX_TMPDIR:-$HOME/.tmux/sockets}/tmux-$uid"
dirs=("$sock_dir" "/tmp/tmux-$uid")
res_dir="${XDG_DATA_HOME:-$HOME/.local/share}/tmux/resurrect"
mru="${XDG_STATE_HOME:-$HOME/.local/state}/tmux/socket-mru"
tt="$HOME/.shell/scripts/init/tt.sh"
win_fmt='#{?session_attached,*, } #{p16:#{=16:session_name}} #{p-2:window_index}  #{p18:#{=18:window_name}} #{pane_current_path}'

_live() { [[ -S "$1" ]] && [[ -n "$(tmux -S "$1" list-sessions -F x 2>/dev/null)" ]]; }

# fzf preview: windows of a live server, or of a backup's last save.
if [[ "${1:-}" == --preview ]]; then
  path=$2 kind=$3
  case $kind in
    live) tmux -S "$path" list-windows -a -F "$win_fmt" 2>/dev/null ;;
    restore)
      echo "down; enter restores the last save:"
      awk -F'\t' '
        $1 == "pane" && !(($2 SUBSEP $3) in dir) { d = $8; sub(/^:/, "", d); dir[$2 SUBSEP $3] = d }
        $1 == "window" { n = $4; sub(/^:/, "", n); w[++c] = $2 SUBSEP $3 SUBSEP n }
        END { for (i = 1; i <= c; i++) { split(w[i], f, SUBSEP)
          printf "  %-16.16s %2s  %-18.18s %s\n", f[1], f[2], f[3], dir[f[1] SUBSEP f[2]] } }
      ' "$res_dir/$(basename "$path")/last" 2>/dev/null ;;
    no_tmux) echo "plain shell, no tmux" ;;
  esac | sed "s|$HOME|~|"
  exit 0
fi

mode=pick client="" current=""
if [[ "${1:-}" == --tt ]]; then
  mode=tt
else
  client="$1"
  [[ "${2:-}" == --last ]] && mode=last
  current="${TMUX%%,*}"
fi

_record() {
  mkdir -p "$(dirname "$mru")"
  { echo "$1"; [[ -n "$current" ]] && echo "$current"; [[ -f "$mru" ]] && grep -vxF -e "$1" -e "${current:-$1}" "$mru"; } \
    | grep -v '^$' | head -50 > "$mru.tmp" && mv "$mru.tmp" "$mru"
}

# Run the attach/start command: in place (tt) or by moving this client (popup).
_go() {
  local path=$1 cmd=$2
  _record "$path"
  if [[ $mode == tt ]]; then
    eval "$cmd"
    exit
  fi
  tmux detach-client -t "$client" -E "$cmd"
  exit 0
}

if [[ $mode == last ]]; then
  if [[ -f "$mru" ]]; then
    while read -r path; do
      [[ "$path" == "$current" ]] && continue
      _live "$path" && _go "$path" "tmux -S '$path' attach"
    done < "$mru"
  fi
  # No previous live socket: fall back to the picker.
  tmux display-popup -c "$client" -E -w60% -h50% "'$self' '$client'"
  exit 0
fi

_rows() {
  local -A seen
  local -a ordered=()
  local p d n
  if [[ -f "$mru" ]]; then
    while read -r p; do [[ -n "$p" && -z "${seen[$p]:-}" ]] && seen[$p]=1 && ordered+=("$p"); done < "$mru"
  fi
  for d in "${dirs[@]}"; do
    for p in "$d"/*; do [[ -z "${seen[$p]:-}" ]] && seen[$p]=1 && ordered+=("$p"); done
  done
  for d in "$res_dir"/*/; do
    p="$sock_dir/$(basename "$d")"
    [[ -z "${seen[$p]:-}" ]] && seen[$p]=1 && ordered+=("$p")
  done

  local live="" restore="" name sessions clients marker
  for p in "${ordered[@]}"; do
    [[ "$p" == "$current" ]] && continue
    name=$(basename "$p")
    if _live "$p"; then
      [[ "$p" == /tmp/* ]] && name+=" (tmp)"
      sessions=$(tmux -S "$p" list-sessions -F '#S')
      clients=$(tmux -S "$p" list-clients 2>/dev/null | wc -l | tr -d ' ')
      # Marker kept outside printf widths: ● is 3 bytes but 1 column.
      marker=" "; ((clients)) && marker="●"
      live+=$(printf '%s\tlive\t%s %-18s %3s  %s' "$p" "$marker" "$name" \
        "$(echo "$sessions" | wc -l | tr -d ' ')s" "$(echo "$sessions" | paste -sd ' ' -)")$'\n'
    elif [[ "$p" == "$sock_dir"/* && -e "$res_dir/$name/last" ]]; then
      restore+=$(printf '%s\trestore\t%s %-18s %3s  %s' "$p" "↻" "$name" "" "down, has a backup")$'\n'
    fi
  done
  printf '%s%s' "$live" "$restore"
  [[ $mode == tt ]] && printf '%s\tno_tmux\t  %s\n' "-" "no tmux"
}

header="enter attach · ctrl-s pick session · ctrl-x kill · new name + enter starts one
● has clients · Ns sessions · ↻ down, restorable"
[[ -n "$current" ]] && header="from: $(basename "$current")    $header"

while true; do
  rows=$(_rows)
  out=$(printf '%s\n' "$rows" | fzf --delimiter=$'\t' --with-nth=3 --no-sort --layout=reverse \
    --print-query --expect=ctrl-s,ctrl-x --prompt="socket> " --header="$header" \
    --preview="'$self' --preview {1} {2}" --preview-window=down,60%,border-top)
  rc=$?
  query=$(sed -n 1p <<< "$out")
  key=$(sed -n 2p <<< "$out")
  row=$(sed -n 3p <<< "$out")
  path=$(cut -f1 <<< "$row")
  kind=$(cut -f2 <<< "$row")

  if [[ -z "$row" ]]; then
    # Nothing matched: a typed name starts a new server (rc 1 = no match, 130 = esc).
    [[ $rc == 1 && -n "$query" ]] || exit 0
    if [[ ! "$query" =~ ^[A-Za-z0-9_.-]+$ ]]; then
      echo "Not a socket name: $query (letters, digits, . _ -)"; read -rsn1; continue
    fi
    _go "$sock_dir/$query" "'$tt' '$query'"
  fi

  case "$key:$kind" in
    ctrl-x:live)
      read -rp "Kill server $(basename "$path") and all its sessions, WITHOUT saving? (y/n) " ok
      [[ "$ok" == y ]] && tmux -S "$path" kill-server
      continue ;;
    ctrl-x:*) continue ;;
    ctrl-s:live)
      session=$(tmux -S "$path" list-sessions -F '#S' | fzf --no-sort --layout=reverse \
        --prompt="$(basename "$path") session> " \
        --preview="tmux -S '$path' list-windows -t {} -F '#{p-2:window_index}  #{p18:#{=18:window_name}} #{pane_current_path}' | sed \"s|$HOME|~|\"" \
        --preview-window=down,60%,border-top) || continue
      _go "$path" "tmux -S '$path' attach -t '=$session'" ;;
    *:live)    _go "$path" "tmux -S '$path' attach" ;;
    *:restore) _go "$path" "'$tt' '$(basename "$path")'" ;;
    *:no_tmux) exec "$HOME/.shell/scripts/gt.sh" no_tmux ;;
  esac
done
