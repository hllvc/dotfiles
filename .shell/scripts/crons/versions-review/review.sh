#!/usr/bin/env bash
# Update review for the tools in .versions. When a tool's installed version
# drifted from the one the config was checked against (or a brew-pinned
# formula has an upgrade held back), a cheap model classifies the changes twice
# and a fixed rule (_rule) turns each run into a verdict:
#
#   ignore          both runs found only harmless changes: `dotctl versions
#                   accept` + a signed commit (a held upgrade gets a "safe to
#                   upgrade" note instead)
#   review/unsure   anything else, including the runs disagreeing: a stronger
#                   model drafts a plan; it waits as a Claude session in a
#                   window of the `updates` tmux session (updates.sh), with a
#                   "Plan ready" notification
#
# Tools with review=strict (tmux, neovim) are always planned. A tool with
# silent=patch (claude-code) is accepted without a plan only for a patch bump;
# a minor or major bump is planned even when triage finds nothing.
#
#   review.sh --auto [tool...]   every review=auto/strict tool that needs it, or just
#                                the named ones (launch agent, brewup)
#   review.sh <tool...>          just these, whatever their review mode — the
#                                manual trigger behind `dotctl versions
#                                review`; prints instead of notifying
#   --defer-plans                with --auto: triage in the foreground, but hand
#                                each Opus plan to a detached `review.sh --auto
#                                <tool>` (log: plans.log) that notifies when
#                                ready — brewup returns without waiting
#
# A tested value of X.Y.x (claude-code) matches every patch release of X.Y, so
# --auto leaves those alone; the range then starts at the last column (the exact
# version last accepted), and `review.sh <tool>` triages last → installed.
#
# A tool with a verify script (verify/<tool>.sh, see `dotctl versions verify`)
# is verified first whenever its installed version has no ok result, wildcard
# patch releases included. A failure is one sticky notification per distinct
# reason; ok and pending stay quiet.
#
# Results are cached per tool for one range (from → target), so a range is
# triaged and planned once. Env overrides, for testing against a clone:
# VERSIONS_REVIEW_REPO, VERSIONS_REVIEW_CACHE, VERSIONS_REVIEW_SESSION,
# VERSIONS_REVIEW_VERIFY_DIR.

set -u

# shellcheck source=../_lib/notify.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/../_lib/notify.sh"

readonly SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
readonly REPO="${VERSIONS_REVIEW_REPO:-$(git -C "$SCRIPT_DIR" rev-parse --show-toplevel)}"
readonly CACHE="${VERSIONS_REVIEW_CACHE:-$HOME/Library/Caches/com.hllvc.versions-review}"
# Where dotctl looks for verify scripts (it reads the same override).
readonly VERIFY_DIR="${VERSIONS_REVIEW_VERIFY_DIR:-$REPO/.shell/scripts/crons/versions-review/verify}"
readonly LOG_DIR="$HOME/Library/Logs/com.hllvc.versions-review"
# launchd's PATH has no ~/.local/bin, where claude lives.
readonly CLAUDE="${VERSIONS_REVIEW_CLAUDE:-$HOME/.local/bin/claude}"
# dotctl and updates.sh read these too.
export VERSIONS_REVIEW_REPO="$REPO" VERSIONS_REVIEW_CACHE="$CACHE"

# The alias, not a pinned id, so runs follow the latest Opus.
readonly TRIAGE_MODEL=opus TRIAGE_BUDGET=2 TRIAGE_TIMEOUT=600
readonly PLAN_MODEL=opus PLAN_BUDGET=3 PLAN_TIMEOUT=900
# Both runs only look: fetched changelogs are untrusted input, so nothing that
# writes is allowed. --add-dir opens the places changes live outside the repo.
readonly READ_TOOLS=(Read Grep Glob WebFetch
  "Bash(git log *)" "Bash(git diff *)" "Bash(git show *)"
  "Bash(git -C * log *)" "Bash(git -C * diff *)" "Bash(git -C * show *)")
readonly READ_DIRS=(/opt/homebrew "$HOME/.oh-my-zsh" "$HOME/.tmux/plugins"
  "$HOME/.local/share/nvim/lazy")

mkdir -p "$CACHE" "$LOG_DIR"

auto=0
defer=0
wanted=()
while [[ $# -gt 0 ]]; do
  case "$1" in
  --auto) auto=1 ;;
  --defer-plans) defer=1 ;;
  -h | --help)
    sed -n '2,/^$/s/^# \{0,1\}//p' "${BASH_SOURCE[0]}"
    exit 0
    ;;
  -*)
    echo "review.sh: unknown option: $1" >&2
    exit 1
    ;;
  *) wanted+=("$1") ;;
  esac
  shift
done
if ((!auto && ${#wanted[@]} == 0)); then
  sed -n '2,/^$/s/^# \{0,1\}//p' "${BASH_SOURCE[0]}"
  exit 1
fi

# ─── helpers ──────────────────────────────────────────────────────────────

# Headless Claude with only the read-only tool set. --restricted ignores the
# user/project/local settings files, so their allow rules (this repo's
# .claude/settings.json is also ~/.claude/settings.json: tmux, aws, …) can't
# reach a run that reads untrusted changelogs; --tools leaves no tool that
# writes. The prompt comes on stdin: --allowedTools is variadic and would
# swallow a prompt argument. Both lists go in as one comma-joined value:
# since 2.1.333 some lists given as several values stop the launch.
#   _claude <model> <budget-usd> <timeout-s> <out.json> [flags…] <<<"$prompt"
_claude() {
  local model="$1" budget="$2" secs="$3" out="$4"
  shift 4
  (cd "$REPO" && /usr/bin/timeout "$secs" "$CLAUDE" -p --model "$model" \
    --max-budget-usd "$budget" --output-format json "$@" \
    --restricted --strict-mcp-config \
    --tools "Read,Grep,Glob,WebFetch,Bash" \
    --add-dir "${READ_DIRS[@]}" \
    --allowedTools "$(IFS=,; echo "${READ_TOOLS[*]}")") >"$out" 2>>"$LOG_DIR/claude.err"
}

_cache_file() {
  echo "$CACHE/$1.json"
}

# A field of the tool's cached record, empty when unset.
_cache_get() {
  jq -r "$2 // empty" "$(_cache_file "$1")" 2>/dev/null
}

# Apply a jq filter to the tool's record (created when missing).
#   _cache_put <tool> [--arg k v …] <filter>
_cache_put() {
  local file
  file="$(_cache_file "$1")"
  shift
  [[ -f "$file" ]] || echo '{}' >"$file"
  jq "$@" "$file" >"$file.tmp" && mv "$file.tmp" "$file"
}

# Facts about the update, appended to both prompts.
_context() {
  cat <<EOF

## This update
- tool: $1
- from (the config was checked against): $2
- to: $3
- installed now: $4
- changes source: $5
- probe (for git-log, the checkout path): $6
EOF
}

_session_exists() {
  find "$HOME/.claude/projects" -maxdepth 2 -name "$1.jsonl" 2>/dev/null | grep -q .
}

# Report something: a notification from the agent, a printed line when run by
# hand. _say <quiet|sticky> <title> <message>
_say() {
  echo "  $2 — $3"
  ((auto)) || return 0
  case "$1" in
  quiet) _notify_quiet "$2" "$3" 15 ;;
  sticky) _notify_sticky "$2" "$3" ;;
  esac
}

# "Plan ready" style notification whose Open action shows the plan's window.
# Detached: alerter waits for the click (the plist sets AbandonProcessGroup).
_notify_open() {
  (
    choice="$(_notify_actionable "$1" "$2" "Open")"
    case "$choice" in
    Open | @CONTENTCLICKED) "$SCRIPT_DIR/updates.sh" switch "$3" ;;
    esac
  ) >/dev/null 2>&1 &
  disown
}

# Run the tool's verify script unless its installed version already passed.
# The record is compared before and after, so a failure notifies once per
# distinct reason.
_verify() {
  local tool="$1" installed="$2" file="$CACHE/$1.verify" before="" after="" v result reason bresult breason
  [[ -f "$VERIFY_DIR/$tool.sh" ]] || return 0
  [[ -f "$file" ]] && before="$(<"$file")"
  [[ "$before" != "$installed ok "* ]] || return 0
  "$REPO/dotctl" versions verify "$tool" || true
  [[ -f "$file" ]] && after="$(<"$file")"
  read -r v result reason <<<"$after"
  read -r _ bresult breason <<<"$before"
  if [[ "$result" == failed && ("$bresult" != failed || "$breason" != "$reason") ]]; then
    _say sticky "Verify failed: $tool $v" "$reason — dotctl versions verify $tool"
  fi
}

# ─── triage ───────────────────────────────────────────────────────────────

# The fixed rule over one run's classification (verdict.schema.json):
# ignore only when the whole range was read, at least one change was listed,
# and every change is harmless — fix/docs/internal/performance, or a feature
# outside what the config uses. A range not fully read is unsure; anything
# else is review. No usable output is unsure.
_rule() {
  jq -r '
    .structured_output as $o
    | if ($o | type) != "object" then "unsure"
      elif $o.read_full_range != true then "unsure"
      elif ($o.changes // []) | length == 0 then "review"
      elif all($o.changes[]; (.kind | IN("fix", "docs", "internal", "performance"))
                             or (.kind == "feature" and .uses_config_area == false))
        then "ignore"
      else "review" end' "$1" 2>/dev/null || echo unsure
}

# Two triage runs classify the changes in tool from → to; the rule turns each
# into a verdict, and only two `ignore`s make an ignore — one lenient run can't
# wave an update through. Disagreement is review. Stored in the cache.
_triage() {
  local tool="$1" from="$2" to="$3" installed="$4" changes="$5" probe="$6"
  local i out rc verdict reason
  local -a rules=() outs=()
  for i in 1 2; do
    out="$CACHE/$tool.triage.$i.json"
    rc=0
    {
      cat "$SCRIPT_DIR/triage.md"
      _context "$tool" "$from" "$to" "$installed" "$changes" "$probe"
    } | _claude "$TRIAGE_MODEL" "$TRIAGE_BUDGET" "$TRIAGE_TIMEOUT" "$out" \
      --no-session-persistence --json-schema "$(cat "$SCRIPT_DIR/verdict.schema.json")" || rc=$?
    # A run without output still needs a summary for the notes.
    jq -e '.structured_output' "$out" >/dev/null 2>&1 ||
      jq -n --arg s "run didn't finish (exit $rc, $(jq -r '.subtype // "no output"' "$out" 2>/dev/null || echo "no output"))" \
        '{structured_output: {read_full_range: false, summary: $s, changes: []}}' >"$out"
    rules+=("$(_rule "$out")")
    outs+=("$out")
    echo "  triage run $i: ${rules[$((i - 1))]} — $(jq -r '.structured_output.summary' "$out")"
  done

  if [[ "${rules[0]}" == "${rules[1]}" ]]; then
    verdict="${rules[0]}"
    reason="$(jq -r '.structured_output.summary' "${outs[0]}")"
  else
    verdict=review
    reason="triage runs disagreed (${rules[0]} vs ${rules[1]}): $(jq -r '.structured_output.summary' "${outs[0]}")"
  fi

  # A record for an older range is superseded, and so is its plan window.
  if [[ -f "$(_cache_file "$tool")" ]]; then
    "$SCRIPT_DIR/updates.sh" close "$tool"
  fi
  rm -f "$(_cache_file "$tool")" "$CACHE/$tool.plan.md"
  jq -s --arg from "$from" --arg to "$to" --arg verdict "$verdict" --arg reason "$reason" \
    --arg r1 "${rules[0]}" --arg r2 "${rules[1]}" --arg at "$(date +%FT%T)" '
    def harmless: (.kind | IN("fix", "docs", "internal", "performance"))
                  or (.kind == "feature" and .uses_config_area == false);
    def line: "\(.kind) (\(if .uses_config_area then "config uses it" else "not used" end)): \(.what)\(if .config_ref != "" then " [\(.config_ref)]" else "" end)";
    {from: $from, to: $to, verdict: $verdict, reason: $reason, triaged_at: $at,
     notable: ([.[].structured_output.changes[] | select(harmless | not) | line] | unique),
     runs: [[$r1, $r2], .] | transpose
       | map({rule: .[0], summary: .[1].structured_output.summary,
              changes: [.[1].structured_output.changes[] | line]})}' \
    "${outs[@]}" >"$(_cache_file "$tool")"
  echo "  triage: $verdict — $reason"
}

# ─── ignore ───────────────────────────────────────────────────────────────

# Accept and commit a no-impact update: .versions plus the files `accept`
# syncs, by pathspec so nothing else is committed. Blocked (wrong branch,
# rebase/merge, uncommitted edits in those files, signing failure) → nothing
# is left changed, one note per distinct reason, and the next run retries.
_auto_accept() {
  local tool="$1" to="$2" reason="$3" why="" branch p dirty file
  local -a files=(.versions)
  while IFS= read -r p; do
    [[ -n "$p" ]] && files+=("$p")
  done < <("$REPO/dotctl" versions mirrors "$tool")

  branch="$(git -C "$REPO" symbolic-ref --short -q HEAD)"
  if [[ "$branch" != main ]]; then
    why="the repo is on ${branch:-a detached HEAD}, not main"
  fi
  for p in rebase-merge rebase-apply MERGE_HEAD CHERRY_PICK_HEAD REVERT_HEAD; do
    if [[ -z "$why" && -e "$(cd "$REPO" && git rev-parse --git-path "$p")" ]]; then
      why="a rebase or merge is in progress"
    fi
  done
  if [[ -z "$why" ]]; then
    dirty="$(git -C "$REPO" status --porcelain -- "${files[@]}" | awk '{ print $2; exit }')"
    [[ -z "$dirty" ]] || why="$dirty has uncommitted changes"
  fi

  if [[ -z "$why" ]]; then
    file="$(_cache_file "$tool")"
    cp "$file" "$file.bak" # accept drops the record; keep it in case we roll back
    if ! "$REPO/dotctl" versions accept "$tool" >/dev/null; then
      why="dotctl versions accept failed"
    elif ! (cd "$REPO" && /usr/bin/timeout 120 git commit -q \
      -m "fix: versions — $tool $to, no config impact" -m "$reason" \
      -- "${files[@]}") >>"$LOG_DIR/git.err" 2>&1; then
      (cd "$REPO" && git checkout -q -- "${files[@]}")
      why="the commit failed (signing? see $LOG_DIR/git.err)"
    fi
    if [[ -z "$why" ]]; then
      rm -f "$file.bak"
      echo "  accepted and committed $tool $to"
      return 0
    fi
    [[ -f "$file" ]] || mv "$file.bak" "$file"
    rm -f "$file.bak"
  fi

  if [[ "$(_cache_get "$tool" .accept)" != "blocked: $why" ]]; then
    _cache_put "$tool" --arg a "blocked: $why" '.accept = $a'
    _say quiet "$tool $to: no config impact" "couldn't auto-accept: $why — the next run retries, or: dotctl versions accept --triaged"
  else
    echo "  still blocked: $why"
  fi
}

# ─── review / unsure ──────────────────────────────────────────────────────

# Opus drafts the plan once per range, in a session the `updates` window
# resumes. Later runs only make sure the window is there.
_plan() {
  local tool="$1" from="$2" to="$3" installed="$4" changes="$5" probe="$6"
  local name="$tool $from→$to" plan uuid rc=0 out="$CACHE/$tool.plan.json" new=0
  plan="$(_cache_get "$tool" .plan)"
  uuid="$(_cache_get "$tool" .session)"

  if [[ -z "$plan" ]]; then
    new=1
    uuid="$(uuidgen | tr '[:upper:]' '[:lower:]')"
    {
      cat "$SCRIPT_DIR/plan.md"
      _context "$tool" "$from" "$to" "$installed" "$changes" "$probe"
      echo
      echo "## Triage notes"
      jq -r '"Verdict: \(.verdict). \(.reason)",
        (.note // empty),
        (.runs[] | "", "Run (\(.rule)): \(.summary)", (.changes[] | "- \(.)"))' "$(_cache_file "$tool")"
    } | _claude "$PLAN_MODEL" "$PLAN_BUDGET" "$PLAN_TIMEOUT" "$out" \
      --session-id "$uuid" --name "updates: $name" || rc=$?

    if [[ "$(jq -r '.subtype // empty' "$out" 2>/dev/null)" == success ]]; then
      plan=ready
    elif _session_exists "$uuid"; then
      plan=incomplete # a cap (budget or the timeout) stopped it mid-way
    else
      plan=failed
    fi
    jq -r '.result // empty' "$out" >"$CACHE/$tool.plan.md" 2>/dev/null
    _cache_put "$tool" --arg plan "$plan" --arg uuid "$uuid" --arg rc "$rc" \
      '.plan = $plan | .session = $uuid | .plan_exit = $rc'
    echo "  plan: $plan (session $uuid, exit $rc)"
  fi

  if [[ "$plan" == failed ]]; then
    ((new)) && _say sticky "Plan failed: $tool $from → $to" "see $LOG_DIR/claude.err"
    return 0
  fi
  if ! "$SCRIPT_DIR/updates.sh" open "$name" "$uuid" 2>>"$LOG_DIR/claude.err"; then
    ((new)) && _say sticky "Plan $plan: $tool $from → $to" \
      "no updates window (personal tmux server down?) — resume: claude --resume $uuid"
    return 0
  fi
  ((new)) || return 0

  if ((auto)); then
    # The time it was drafted, since the alert may be read much later.
    if [[ "$plan" == ready ]]; then
      _notify_open "Plan ready: $tool $from → $to" "$(date +%H:%M) · $(_cache_get "$tool" .reason)" "$name"
    else
      _notify_open "Plan incomplete: $tool $from → $to" "$(date +%H:%M) · Stopped at a cap — open to continue" "$name"
    fi
  else
    echo "  window: $name (personal socket, session ${VERSIONS_REVIEW_SESSION:-updates})"
    if [[ "${TMUX:-}" == "$HOME/.tmux/sockets/tmux-$(id -u)/personal,"* ]]; then
      "$SCRIPT_DIR/updates.sh" switch "$name"
    fi
  fi
}

# ─── main ─────────────────────────────────────────────────────────────────

_review_tool() {
  local tool="$1" review="$2" silent="$3" tested="$4" from="$5" installed="$6" held="$7" changes="$8" probe="$9" to
  if [[ "$installed" == "-" ]]; then
    echo "$tool: probe printed nothing — skipped"
    return 0
  fi
  _verify "$tool" "$installed"
  to="$installed"
  [[ "$held" == "-" ]] || to="$held"
  # --auto: a patch release inside an X.Y.x wildcard is not drift. By hand,
  # anything past the last accepted version is reviewed.
  if ((auto)) && "$REPO/dotctl" versions matches "$tested" "$to"; then
    return 0
  fi
  if [[ "$to" == "$from" ]]; then
    ((auto)) || echo "$tool: at its tested version ($from), nothing to review"
    return 0
  fi

  echo "$tool: $from → $to"
  if [[ "$(_cache_get "$tool" .from)" == "$from" && "$(_cache_get "$tool" .to)" == "$to" ]]; then
    echo "  triage (cached): $(_cache_get "$tool" .verdict) — $(_cache_get "$tool" .reason)"
  else
    _triage "$tool" "$from" "$to" "$installed" "$changes" "$probe"
  fi

  # Harmless per triage, but not allowed to be accepted silently: strict tools
  # never are, and a tool limited to silent patch accepts doesn't take a minor or
  # major bump. Both are planned instead; the plan prompt says why.
  local -i plan_anyway=0
  if [[ "$(_cache_get "$tool" .verdict)" == ignore ]]; then
    if [[ "$review" == strict ]]; then
      plan_anyway=1
      _cache_put "$tool" '.note = "Review mode is strict for this tool: it is planned even when triage finds no impact."'
    elif [[ "$silent" == patch && "$("$REPO/dotctl" versions level "$from" "$to")" != patch ]]; then
      plan_anyway=1
      _cache_put "$tool" '.note = "Triage found no impact, but this is a minor or major bump and this tool only accepts patch bumps without a plan, so it is planned anyway."'
    fi
  fi
  if [[ "$(_cache_get "$tool" .verdict)" == ignore ]] && ((!plan_anyway)); then
    if [[ "$to" != "$installed" ]]; then
      # Held by a brew pin: never upgraded from here, only flagged once.
      if [[ "$(_cache_get "$tool" .notified)" != true ]]; then
        _say quiet "$tool $to: no config impact" "safe to upgrade: dotctl versions upgrade $tool"
        _cache_put "$tool" '.notified = true'
      fi
    else
      _auto_accept "$tool" "$to" "$(_cache_get "$tool" .reason)"
    fi
  elif ((defer)) && [[ -z "$(_cache_get "$tool" .plan)" ]]; then
    # The cached verdict lets the detached run go straight to the plan.
    nohup bash -c 'echo "── $(date "+%F %T") ──"; exec bash "$0" --auto "$1"' \
      "$SCRIPT_DIR/review.sh" "$tool" >>"$LOG_DIR/plans.log" 2>&1 &
    disown
    echo "  plan: drafting in the background (notification when ready; log: $LOG_DIR/plans.log)"
  else
    _plan "$tool" "$from" "$to" "$installed" "$changes" "$probe"
  fi
}

rows="$("$REPO/dotctl" versions rows)" || exit 1
found=()
while IFS=$'\t' read -r tool review silent tested from installed held changes probe; do
  if ((auto)); then
    [[ "$review" == auto || "$review" == strict ]] || continue
    if ((${#wanted[@]})); then
      [[ " ${wanted[*]} " == *" $tool "* ]] || continue
      found+=("$tool")
    fi
  else
    [[ " ${wanted[*]} " == *" $tool "* ]] || continue
    found+=("$tool")
  fi
  _review_tool "$tool" "$review" "$silent" "$tested" "$from" "$installed" "$held" "$changes" "$probe"
done <<<"$rows"

if ((${#wanted[@]})); then
  for tool in "${wanted[@]}"; do
    [[ " ${found[*]:-} " == *" $tool "* ]] || echo "$tool: not in .versions" >&2
  done
fi
exit 0
