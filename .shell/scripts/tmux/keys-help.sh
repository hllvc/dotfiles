#!/usr/bin/env bash
# Searchable help for prefix keys: every prefix-table key that has a note, ours
# (notes starting with ★, set via `bind -N` in .tmux.conf) first, then tmux's
# defaults. Enter closes the popup and presses prefix+key on the original client.
#
#   keys-help.sh <client_name>   fzf picker (runs in a popup)
#   keys-help.sh --list          print the formatted list and exit
#
# Bound to prefix+? (via run-shell, so #{client_name} is expanded).

client="$1"

# Lines: "<key>\t<marker> <key padded> <description>"; the first field stays
# hidden in fzf and is what gets pressed.
_list() {
  local rows width
  rows=$(tmux list-keys -T prefix -F '#{key_string}	#{key_note}' | awk -F'\t' '$2 != ""')
  width=$(awk -F'\t' '{ if (length($1) > w) w = length($1) } END { print w }' <<< "$rows")
  {
    grep -F '	★ ' <<< "$rows" | LC_ALL=C sort -t$'\t' -k1,1
    grep -vF '	★ ' <<< "$rows" | LC_ALL=C sort -t$'\t' -k1,1
  } | while IFS=$'\t' read -r key note; do
    # Marker kept outside printf widths: ★ is 3 bytes but 1 column.
    marker=" "
    [[ "$note" == "★ "* ]] && marker="★" && note="${note#★ }"
    printf '%s\t%s %-*s  %s\n' "$key" "$marker" "$width" "$key" "$note"
  done
}

if [[ "$client" == --list ]]; then
  _list | cut -f2-
  exit 0
fi

pick=$(_list | fzf --delimiter=$'\t' --with-nth=2.. --no-sort --layout=reverse \
  --prompt='keys> ' --header='enter: run · esc: close') || exit 0
key="${pick%%$'\t'*}"
[[ -n "$key" ]] || exit 0

# tmux treats a bare ";" argument as a command separator; "\;" is the literal key.
[[ "$key" == *";" ]] && key="${key%;}\\;"

# Press it after this popup has closed, so a menu or popup the key opens is not
# blocked by this one: put the client in the prefix table, then send the key to
# the client (-K), where it is looked up like a typed key. Quoted with %q (tmux's
# #{q:} leaves ~ and \ alone); # doubled, as run-shell expands formats first.
# The trailing redirect keeps the string from ending in "\;", which tmux would
# also unescape in run-shell's own argument.
cmd=$(printf 'tmux switch-client -c %q -T prefix && tmux send-keys -K -c %q -- %q 2>/dev/null' \
  "$client" "$client" "$key")
tmux run-shell -b -d 0.1 "${cmd//#/##}"
