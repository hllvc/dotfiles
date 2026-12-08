#!/usr/bin/env bash
#
# Verify step for extrakto (see dotctl versions verify): the plugin still loads
# from .tmux.conf, binds its key, and extracts what the config relies on.
#
#   extrakto.sh <installed-version>     run from the repo root
#
# Exit 0 = verified, anything else = failed; the first stdout line is a stable
# reason, detail lines follow. A check that can't run fails.
#
# - In a throwaway server (lib/tmux-server.sh): the prefix key from
#   @extrakto_key is bound, carries a ★ note (plugin-key-notes.sh), and the
#   script its command runs exists and is executable.
# - python3 runs extrakto.py --all on a line with a path and a URL and both
#   come out.
# - Every extrakto option .tmux.conf sets is still read by the plugin's code.

set -u

v="${1:-}"
if [[ ! "$v" =~ ^[0-9a-f]{7,40}$ ]]; then
  echo "installed version argument is not a git SHA"
  exit 2
fi

# shellcheck source=lib/tmux-server.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib/tmux-server.sh"
ok_reason="verified: key binding, extraction, options"
plug="$HOME/.tmux/plugins/extrakto"

vt_start extrakto
key="$(vt show-option -gqv @extrakto_key)"
line="$(vt_bind prefix "${key:-tab}")"
if [[ -z "$key" || -z "$line" ]]; then
  fail "@extrakto_key is not bound in the prefix table" "key: ${key:-unset}"
else
  [[ "$(vt_note "$key")" == *★* ]] || fail "the extrakto key has no ★ note" "$line"
  p="$(vt_path "$line")"
  [[ -n "$p" && -f "$p" && -x "$p" ]] || fail "the extrakto key runs no executable script" "$line"
fi

if ! command -v python3 >/dev/null; then
  fail "python3 not found"
else
  out="$(printf 'see /usr/local/bin/verify-x and https://example.com/a?b=1 ok\n' |
    python3 "$plug/extrakto.py" --all 2>&1)"
  grep -qxF /usr/local/bin/verify-x <<<"$out" || fail "extrakto.py --all no longer extracts a path" "$(head -3 <<<"$out")"
  grep -qxF 'https://example.com/a?b=1' <<<"$out" || fail "extrakto.py --all no longer extracts a URL" "$(head -3 <<<"$out")"
fi

while read -r o; do
  grep -rqF --include='*.py' --include='*.sh' --include='*.tmux' -- "$o" "$plug" ||
    fail "extrakto no longer reads an option .tmux.conf sets" "$o"
done < <(grep -oE '^set -g @extrakto_[a-z_]+' .tmux.conf | awk '{print $3}')

finish
