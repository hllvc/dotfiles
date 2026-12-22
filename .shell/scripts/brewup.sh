#!/usr/bin/env bash
#
# brewup: the manual Homebrew upgrade.
#
#   brewup       upgrade everything (lib/brew-upgrade.sh, shared with the
#                homebrew-update cron), update the nvim plugins (Lazy sync,
#                lazy-lock.json committed), then report tools in .versions
#                that aren't at their tested version and triage them right away
#   brewup -n    preview: what's outdated and what the brew pins would let
#                through or hold; installs nothing
#
# Triage is the versions-review pipeline: verdicts print here; plans that need
# drafting run in the background and notify when ready ("Plan ready").

set -u

# ~/.shell links into the dotfiles repo, so the physical path leads to it.
readonly SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
readonly REPO_ROOT="$(git -C "$SCRIPT_DIR" rev-parse --show-toplevel 2>/dev/null)"
readonly DOTCTL="$REPO_ROOT/dotctl"
readonly CORE="$SCRIPT_DIR/lib/brew-upgrade.sh"
readonly REVIEW="$SCRIPT_DIR/crons/versions-review/review.sh"

_usage() {
  sed -n '3,/^$/s/^# \{0,1\}//p' "${BASH_SOURCE[0]}"
}

_section() {
  printf '\n── %s ──\n' "$1"
}

_preview() {
  _section "brew update"
  brew update || return 1
  _section "outdated (formulae + greedy casks)"
  brew outdated --greedy --greedy-auto-updates --greedy-latest
  _section "pinned formulae (.versions pin levels)"
  local held
  held="$("$DOTCTL" versions auto -n)"
  echo "${held:-all pinned formulae are current}"
}

# Lazy plugin update, after brew so it runs on the neovim just installed. The
# new lazy-lock.json is committed on its own: the nvim-plugins row in .versions
# probes that file's last commit, so the triage below then reviews the plugin
# changes like any other drift. Blocked (not on main, rebase/merge, lock already
# edited by hand) → the plugins stay as they are.
_nvim_plugins() {
  local lock=.config/nvim/lazy-lock.json branch p before
  command -v nvim >/dev/null || {
    echo "nvim not found, skipped"
    return 0
  }
  branch="$(git -C "$REPO_ROOT" symbolic-ref --short -q HEAD)"
  if [[ "$branch" != main ]]; then
    echo "skipped: the dotfiles repo is on ${branch:-a detached HEAD}, not main"
    return 0
  fi
  for p in rebase-merge rebase-apply MERGE_HEAD CHERRY_PICK_HEAD REVERT_HEAD; do
    if [[ -e "$(git -C "$REPO_ROOT" rev-parse --path-format=absolute --git-path "$p")" ]]; then
      echo "skipped: a rebase or merge is in progress"
      return 0
    fi
  done
  if [[ -n "$(git -C "$REPO_ROOT" status --porcelain -- "$lock")" ]]; then
    echo "skipped: $lock has uncommitted changes"
    return 0
  fi

  before="$(git -C "$REPO_ROOT" rev-parse HEAD)"
  # sync = install missing + clean removed + update; the bang waits for it.
  nvim --headless "+Lazy! sync" +qa || return 1
  # :TSUpdate (nvim-treesitter's build) is async and +qa kills it before the
  # parsers compile, leaving queries newer than the parsers. Update and wait.
  nvim --headless -c 'lua require("nvim-treesitter").update():wait(300000)' +qa || return 1
  echo

  if [[ -z "$(git -C "$REPO_ROOT" status --porcelain -- "$lock")" ]]; then
    echo "all plugins current"
    return 0
  fi
  # Body: one line per changed plugin, old → new commit.
  local body
  body="$(git -C "$REPO_ROOT" diff -U0 -- "$lock" | awk '
    /^[-+] *"/ {
      match($0, /"[^"]+"/); name = substr($0, RSTART + 1, RLENGTH - 2)
      match($0, /"commit": *"[0-9a-f]+/); c = substr($0, RSTART, RLENGTH)
      sub(/.*"/, "", c); c = substr(c, 1, 7)
      if (substr($0, 1, 1) == "-") old[name] = c; else new[name] = c
      seen[name] = 1
    }
    END {
      for (n in seen) printf "%s %s → %s\n", n, (n in old ? old[n] : "new"), (n in new ? new[n] : "removed")
    }' | sort)"
  echo "$body"
  if ! git -C "$REPO_ROOT" commit -q -m "feat: nvim — plugin updates" -m "$body" -- "$lock"; then
    echo "the commit failed; $lock is left changed"
    return 1
  fi
  echo "committed $(git -C "$REPO_ROOT" rev-parse --short HEAD) (from $(git -C "$REPO_ROOT" rev-parse --short "$before"))"
}

case "${1:-}" in
"") ;;
-n)
  _preview
  exit
  ;;
-h | --help)
  _usage
  exit 0
  ;;
*)
  echo "brewup: unknown option: $1" >&2
  _usage >&2
  exit 1
  ;;
esac

failed_file="$(mktemp)"
trap 'rm -f "$failed_file"' EXIT
# Ctrl-C ends the whole run, not just the brew step it lands in.
trap 'exit 130' INT

# Straight to the terminal: brew keeps its progress bars and colors, and cask
# sudo prompts work.
BREW_UPGRADE_FAILED_FILE="$failed_file" bash "$CORE"
(($? == 130)) && exit 130

_section "nvim plugins"
if ! _nvim_plugins; then
  # Same one-line list the brew steps leave there.
  prev="$(<"$failed_file")"
  echo "${prev:+$prev, }nvim plugins" >"$failed_file"
fi

_section "versions"
# Prints only what isn't ok (or says all is), plus the recent silent accepts.
if ! "$DOTCTL" versions status --issues; then
  _section "triage"
  bash "$REVIEW" --auto --defer-plans
fi

if [[ -s "$failed_file" ]]; then
  printf '\nbrewup: FAILED: %s (see above)\n' "$(<"$failed_file")"
  exit 1
fi
