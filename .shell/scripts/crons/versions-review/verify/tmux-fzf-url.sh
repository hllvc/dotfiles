#!/usr/bin/env bash
#
# Verify step for tmux-fzf-url (see dotctl versions verify): the plugin still
# binds its key as .tmux.conf expects, and its xre binary is the one it pins.
#
#   tmux-fzf-url.sh <installed-version>     run from the repo root
#
# Exit 0 = verified, anything else = failed; the first stdout line is a stable
# reason, detail lines follow. A check that can't run fails.
#
# - In a throwaway server (lib/tmux-server.sh): the prefix key from
#   @fzf-url-bind is bound with a ★ note, runs fzf-url.sh (which exists), and
#   passes @fzf-url-history-limit as its first argument.
# - XRE_VERSION in fzf-url.sh equals bin/xre --version. Otherwise the next
#   prefix u would `curl | bash` a new xre, so xre must be installed by hand
#   first, after checking its release digest.
# - xre, through the plugin's own xre_extract (fzf-url.sh sourced with its
#   __FZF_URL_TESTING guard, so no fzf opens), finds a URL in a sample line.

set -u

v="${1:-}"
if [[ ! "$v" =~ ^[0-9a-f]{7,40}$ ]]; then
  echo "installed version argument is not a git SHA"
  exit 2
fi

# shellcheck source=lib/tmux-server.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib/tmux-server.sh"
ok_reason="verified: key binding, history limit, xre version, extraction"
plug="$HOME/.tmux/plugins/tmux-fzf-url"
script="$plug/fzf-url.sh" xre="$plug/bin/xre"

vt_start tmux-fzf-url
key="$(vt show-option -gqv @fzf-url-bind)"
limit="$(vt show-option -gqv @fzf-url-history-limit)"
line="$(vt_bind prefix "${key:-u}")"
if [[ -z "$key" || -z "$line" ]]; then
  fail "@fzf-url-bind is not bound in the prefix table" "key: ${key:-unset}"
else
  [[ "$(vt_note "$key")" == *★* ]] || fail "the fzf-url key has no ★ note" "$line"
  p="$(vt_path "$line")"
  [[ "$p" == */fzf-url.sh && -f "$p" ]] || fail "the fzf-url key does not run an existing fzf-url.sh" "$line"
  # list-keys prints: ... run-shell -b "<script> <limit> ..."
  first="$(sed -E 's/.*fzf-url\.sh +//' <<<"$line" | awk '{print $1}')"
  [[ -n "$limit" && "$first" == "$limit" ]] ||
    fail "the fzf-url key no longer passes @fzf-url-history-limit first" "limit ${limit:-unset}, got ${first:-nothing}" "$line"
fi

want="$(sed -nE 's/^XRE_VERSION="?([^"]*)"?$/\1/p' "$script" 2>/dev/null | head -1)"
have="$("$xre" --version 2>/dev/null | awk '{print $2}')"
if [[ -z "$want" ]]; then
  fail "XRE_VERSION not found in fzf-url.sh"
elif [[ "$have" != "$want" ]]; then
  fail "xre must be re-installed by hand after verifying its release digest (fzf-url.sh pins a different xre)" \
    "fzf-url.sh wants $want, bin/xre is ${have:-missing}; the next prefix u would curl | bash it"
fi

if [[ -n "$want" && "$have" == "$want" ]]; then
  if grep -q '__FZF_URL_TESTING' "$script"; then
    out="$(printf 'see https://example.com/a?b=1 ok\n' |
      __FZF_URL_TESTING=1 bash -c '. "$1" && xre_extract' _ "$script" 2>&1)"
    grep -qF 'https://example.com/a?b=1' <<<"$out" || fail "xre_extract no longer finds a URL" "$(head -3 <<<"$out")"
  else
    fail "fzf-url.sh lost its __FZF_URL_TESTING source guard, extraction can't be checked safely"
  fi
fi

finish
