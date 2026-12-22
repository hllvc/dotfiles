#!/usr/bin/env bash
#
# brewup: the manual Homebrew upgrade.
#
#   brewup       upgrade everything (lib/brew-upgrade.sh, shared with the
#                homebrew-update cron), update the nvim plugins, treesitter
#                parsers and Mason packages (lazy-lock.json and mason-lock.json
#                committed), then report tools in .versions that aren't at
#                their tested version and triage them right away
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
readonly LAZY_LOCKFILE=.config/nvim/lazy-lock.json
readonly MASON_LOCKFILE=.config/nvim/mason-lock.json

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

# Why a lockfile can't be committed now; fails (prints nothing) when it can.
_lock_blocked() {
  local lock="$1" branch p
  command -v nvim >/dev/null || {
    echo "nvim not found"
    return 0
  }
  branch="$(git -C "$REPO_ROOT" symbolic-ref --short -q HEAD)"
  if [[ "$branch" != main ]]; then
    echo "the dotfiles repo is on ${branch:-a detached HEAD}, not main"
    return 0
  fi
  for p in rebase-merge rebase-apply MERGE_HEAD CHERRY_PICK_HEAD REVERT_HEAD; do
    if [[ -e "$(git -C "$REPO_ROOT" rev-parse --path-format=absolute --git-path "$p")" ]]; then
      echo "a rebase or merge is in progress"
      return 0
    fi
  done
  if [[ -n "$(git -C "$REPO_ROOT" status --porcelain -- "$lock")" ]]; then
    echo "$lock has uncommitted changes"
    return 0
  fi
  return 1
}

# Commit a changed lockfile on its own, with one "name old → new" line per entry
# in the body.   _commit_lock <lock> <json key of the version> <subject>
_commit_lock() {
  local lock="$1" key="$2" subject="$3" body before
  if [[ -z "$(git -C "$REPO_ROOT" status --porcelain -- "$lock")" ]]; then
    echo "all current"
    return 0
  fi
  before="$(git -C "$REPO_ROOT" rev-parse --short HEAD)"
  body="$(git -C "$REPO_ROOT" diff -U0 -- "$lock" | awk -v key="$key" '
    /^[-+] *"/ {
      match($0, /"[^"]+"/); name = substr($0, RSTART + 1, RLENGTH - 2)
      if (!match($0, "\"" key "\": *\"[^\"]+")) next
      v = substr($0, RSTART, RLENGTH); sub(/.*"/, "", v)
      if (key == "commit") v = substr(v, 1, 7)
      if (substr($0, 1, 1) == "-") old[name] = v; else new[name] = v
      seen[name] = 1
    }
    END {
      for (n in seen) {
        o = n in old ? old[n] : "new"; w = n in new ? new[n] : "removed"
        if (o != w) printf "%s %s → %s\n", n, o, w
      }
    }' | sort)"
  echo "$body"
  if ! git -C "$REPO_ROOT" commit -q -m "$subject" -m "$body" -- "$lock"; then
    echo "the commit failed; $lock is left changed"
    return 1
  fi
  echo "committed $(git -C "$REPO_ROOT" rev-parse --short HEAD) (from $before)"
}

# One step of lib/nvim-update.lua; fails when any part of the step failed.
_nvim_update() {
  NVIM_UPDATE="$1" MASON_LOCK="$REPO_ROOT/$MASON_LOCKFILE" \
    nvim --headless -c "luafile $SCRIPT_DIR/lib/nvim-update.lua"
}

# Plugins (with their treesitter parsers) and Mason packages, after brew so they
# run on the neovim just installed. Each lockfile is committed on its own: the
# nvim-plugins and nvim-mason rows in .versions probe its last commit, so the
# triage below reviews the changes like any other drift. A failed update still
# commits what did change, since a lock left dirty would block every later run.
_nvim_plugins() {
  local why rc=0
  if why="$(_lock_blocked "$LAZY_LOCKFILE")"; then
    echo "skipped: $why"
    return 0
  fi
  _nvim_update plugins || rc=1
  _nvim_update parsers || rc=1
  echo
  _commit_lock "$LAZY_LOCKFILE" commit "feat: nvim — plugin updates" || rc=1
  return "$rc"
}

_nvim_mason() {
  local why rc=0
  if why="$(_lock_blocked "$MASON_LOCKFILE")"; then
    echo "skipped: $why"
    return 0
  fi
  _nvim_update mason || rc=1
  _commit_lock "$MASON_LOCKFILE" version "feat: nvim — mason updates" || rc=1
  return "$rc"
}

# Add to the one-line failure list the brew steps start.
_failed() {
  local prev
  prev="$(<"$failed_file")"
  echo "${prev:+$prev, }$1" >"$failed_file"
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
_nvim_plugins || _failed "nvim plugins"

_section "nvim mason packages"
_nvim_mason || _failed "nvim mason packages"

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
