#!/usr/bin/env bash
#
# Verify step for tpm (see dotctl versions verify): tpm still binds its keys
# and every plugin .tmux.conf lists is installed.
#
#   tpm.sh <installed-version>     run from the repo root
#
# Exit 0 = verified, anything else = failed; the first stdout line is a stable
# reason, detail lines follow. A check that can't run fails.
#
# - In a throwaway server (lib/tmux-server.sh): prefix I, U and M-u are bound,
#   each with a ★ note, and the script each runs exists.
# - Every `set -g @plugin 'owner/name'` in .tmux.conf has ~/.tmux/plugins/name.

set -u

v="${1:-}"
if [[ ! "$v" =~ ^[0-9a-f]{7,40}$ ]]; then
  echo "installed version argument is not a git SHA"
  exit 2
fi

# shellcheck source=lib/tmux-server.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib/tmux-server.sh"
ok_reason="verified: install, update and clean keys, plugin directories"

vt_start tpm
for key in I U M-u; do
  line="$(vt_bind prefix "$key")"
  p="$(vt_path "$line")"
  if [[ -z "$line" ]]; then
    fail "a tpm key is not bound in the prefix table" "key: $key"
    continue
  fi
  [[ "$(vt_note "$key")" == *★* ]] || fail "a tpm key has no ★ note" "$line"
  [[ "$p" == */tpm/* && -f "$p" ]] || fail "a tpm key runs no existing tpm script" "$line"
done

plugins="$(sed -nE "s/^set -g @plugin '([^']+)'.*/\1/p" .tmux.conf)"
[[ -n "$plugins" ]] || fail "no @plugin lines found in .tmux.conf"
for pl in $plugins; do
  [[ -d "$HOME/.tmux/plugins/${pl##*/}" ]] || fail "a plugin in .tmux.conf is not installed" "$pl"
done

finish
