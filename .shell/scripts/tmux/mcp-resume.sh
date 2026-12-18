#!/usr/bin/env bash
#
# Restart the Claude session in a pane with MCP servers picked from a list.
#
# Finds the pane's Claude session (claude-pane.sh), opens an fzf multi-picker of
# cmcp names (connector aliases + configured servers, plus "-" for none when the
# session has some), then hands
# `cmcp -0 <picks> -- --resume <session id>` to replace-pane.sh, which respawns
# the pane in place and types it into the fresh shell. The picks are the whole
# set (-0), so defaults the session left out stay out.
#
# Bound to prefix+C-p in a popup. Usage: mcp-resume.sh [<pane id>]
set -uo pipefail

scripts="$HOME/.shell/scripts"
pane="${1:-${TMUX_PANE:-}}"

_say() {
  tmux display-message "mcp-resume: $1" 2>/dev/null || printf 'mcp-resume: %s\n' "$1"
}

if [[ -z "$pane" ]]; then
  _say "not inside a tmux pane"
  exit 1
fi

current="$("$scripts/tmux/claude-pane.sh" "$pane")"
if [[ -z "$current" ]]; then
  _say "no Claude session running in this pane"
  exit 1
fi

# Popups get tmux's environment, not the shell's: load the personal fzf
# mappings from the same place the shell does.
if [[ -z "${FZF_DEFAULT_OPTS:-}" ]]; then
  eval "$(grep -m1 '^export FZF_DEFAULT_OPTS=' "$HOME/.shell/profile")"
fi

# Servers the session runs with now: cmcp's own answer (-d) for its args
# (shell-quoted, before the first " -- "), or the defaults for a plain
# `claude`. They go first in the list and start selected, since a reload is
# usually adding to the set, not replacing it.
names="$("$scripts/cmcp.sh" -n)"
cur=()
if [[ $current == cmcp* ]]; then
  rest_of="${current%% -- *}"
  eval "cur=(${rest_of#cmcp})"
fi
mapfile -t now < <("$scripts/cmcp.sh" -d ${cur[@]+"${cur[@]}"} 2>/dev/null)
if printf '%s\n' ${now[@]+"${now[@]}"} | grep -q -- '^-a '; then
  mapfile -t now <<<"$names"
fi
ordered=() rest=()
while IFS= read -r name; do
  if printf '%s\n' "${now[@]}" | grep -qxF -- "$name"; then
    ordered+=("$name")
  else
    rest+=("$name")
  fi
done <<<"$names"

# "-" (offered when the session has servers) drops them all. It sits on top,
# where the cursor starts: deselect everything and Enter lands on it. Picked
# along with servers it is ignored, so select-all still means all.
head=()
(( ${#now[@]} == 0 )) || head=(-)
preselect=
for (( i = ${#head[@]} + 1; i <= ${#head[@]} + ${#ordered[@]}; i++ )); do
  preselect+="pos($i)+select+"
done

picks="$(
  printf '%s\n' ${head[@]+"${head[@]}"} ${ordered[@]+"${ordered[@]}"} ${rest[@]+"${rest[@]}"} \
    | fzf --multi --reverse --prompt='mcp> ' \
        ${preselect:+--bind "load:${preselect}first"} \
        --header="now: $( (( ${#now[@]} )) && echo "${now[*]}" || echo 'no MCP servers')"
)" || exit 0
picks="$(grep -vx -- - <<<"$picks")"

if [[ -z "$picks" ]]; then
  (( ${#now[@]} )) || exit 0
  "$scripts/tmux/replace-pane.sh" "$pane" "$("$scripts/tmux/claude-pane.sh" "$pane" -0)"
  exit 0
fi

# Every name picked: -a, which also covers remote servers cmcp has no alias for.
if [[ $(wc -l <<<"$picks") -eq $(wc -l <<<"$names") ]]; then
  args=(-a)
else
  mapfile -t args <<<"$picks"
  args=(-0 "${args[@]}")
fi

"$scripts/tmux/replace-pane.sh" "$pane" "$("$scripts/tmux/claude-pane.sh" "$pane" "${args[@]}")"
