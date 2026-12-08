#!/usr/bin/env bash
#
# Verify step for tmux-suspend (see dotctl versions verify): the plugin's keys,
# as suspend-keys.sh moves them, still work the way .tmux.conf describes.
#
#   tmux-suspend.sh <installed-version>     run from the repo root
#
# Exit 0 = verified, anything else = failed; the first stdout line is a stable
# reason, detail lines follow. A check that can't run fails.
#
# In a throwaway server (lib/tmux-server.sh): the root table has nothing on
# @suspend_key; prefix C-b runs the plugin's scripts/suspend.sh and has a ★
# note; suspended C-f switches to suspended-prefix, where C-b runs
# scripts/resume.sh; both scripts exist.

set -u

v="${1:-}"
if [[ ! "$v" =~ ^[0-9a-f]{7,40}$ ]]; then
  echo "installed version argument is not a git SHA"
  exit 2
fi

# shellcheck source=lib/tmux-server.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib/tmux-server.sh"
ok_reason="verified: suspend and resume keys"

vt_start tmux-suspend
src="$(vt show-option -gqv @suspend_key)"
[[ -z "$(vt_bind root "${src:-F12}")" ]] || fail "@suspend_key is still bound in the root table" "$(vt_bind root "${src:-F12}")"

# want <table> <key> <script suffix> <what>
want() {
  local line p
  line="$(vt_bind "$1" "$2")"
  p="$(vt_path "$line")"
  if [[ "$p" != *"/tmux-suspend/scripts/$3" ]]; then
    fail "$1 $2 does not run tmux-suspend's $3" "${line:-unbound}"
  elif [[ ! -f "$p" ]]; then
    fail "tmux-suspend's $3 is missing" "$p"
  fi
}

want prefix C-b suspend.sh
[[ "$(vt_note C-b)" == *★* ]] || fail "prefix C-b has no ★ note"
[[ "$(vt_bind suspended C-f)" == *"switch-client -T suspended-prefix"* ]] ||
  fail "suspended C-f does not switch to suspended-prefix" "$(vt_bind suspended C-f)"
want suspended-prefix C-b resume.sh

finish
