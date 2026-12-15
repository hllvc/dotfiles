#!/usr/bin/env bash
# Advisory adversarial review of the current branch by Codex, via the codex
# plugin's task runtime (read-only sandbox; review commands can't set effort).
#
# usage: advise.sh [--tier standard|high-risk] [--base <branch|ref>] [--dirty]
#                  [--model <m>] [--effort <e>] [focus text...]
#
# Default scope is the committed range <merge-base>..HEAD (what the PR ships).
# --dirty reviews the live worktree instead (committed + uncommitted + untracked).
set -euo pipefail

tier=standard base="" model="" effort=high dirty=0
while [[ $# -gt 0 ]]; do
  case "$1" in
    --tier) tier=$2; shift 2 ;;
    --base) base=$2; shift 2 ;;
    --dirty) dirty=1; shift ;;
    --model) model=$2; shift 2 ;;
    --effort) effort=$2; shift 2 ;;
    --) shift; break ;;
    -*) echo "unknown flag: $1" >&2; exit 2 ;;
    *) break ;;
  esac
done
focus="${*:-none given; review the whole change}"

case "$tier" in
  standard) : "${model:=gpt-6.2-sol}" ;;
  high-risk) : "${model:=gpt-6.3-astra}" ;;
  *) echo "tier must be standard or high-risk" >&2; exit 2 ;;
esac

# Plugin: prefer the user-scope install, else a project install for this repo,
# else the newest cached version; accept a candidate only if the companion exists.
cfg="${CLAUDE_CONFIG_DIR:-$HOME/.claude}"
top=$(git rev-parse --show-toplevel)
companion=""
while IFS= read -r cand; do
  [[ -n "$cand" && -f "${cand%/}/scripts/codex-companion.mjs" ]] && { companion="${cand%/}/scripts/codex-companion.mjs"; break; }
done < <(
  jq -r --arg top "$top" '
    [.plugins | to_entries[] | select(.key|startswith("codex@")) | .value[]] as $e
    | ($e[] | select(.scope=="user") | .installPath),
      ($e[] | select(.projectPath==$top) | .installPath)' \
    "$cfg/plugins/installed_plugins.json" 2>/dev/null || true
  ls -d "$cfg"/plugins/cache/openai-codex/codex/*/ 2>/dev/null | sort -rV || true
)
[[ -n "$companion" ]] || { echo "codex-advise: codex plugin not found under $cfg/plugins; run /codex:setup" >&2; exit 1; }

# Base: compare against the remote-tracking ref the PR targets.
if [[ -z "$base" ]]; then
  base=$(git symbolic-ref -q --short refs/remotes/origin/HEAD 2>/dev/null || true)
  [[ -n "$base" ]] || { echo "codex-advise: origin/HEAD not set; pass --base <target branch>" >&2; exit 2; }
elif [[ "$base" != origin/* ]] && git show-ref -q --verify "refs/remotes/origin/$base"; then
  base="origin/$base"
fi
git rev-parse -q --verify "$base^{commit}" >/dev/null || { echo "codex-advise: base '$base' is not a commit" >&2; exit 2; }
mb=$(git merge-base "$base" HEAD)
head=$(git rev-parse HEAD)
branch=$(git branch --show-current)

if (( dirty )); then
  scope="the live worktree against merge-base $mb: committed, uncommitted and untracked changes"
  gather="\`git diff $mb\`, \`git diff --stat $mb\`, \`git status --short --untracked-files=all\` (read untracked files directly), \`git log --oneline $mb..HEAD\`"
else
  [[ -z "$(git status --porcelain)" ]] || echo "codex-advise: worktree is dirty; uncommitted changes are out of scope (use --dirty to include)" >&2
  [[ "$mb" != "$head" ]] || { echo "codex-advise: no commits between $base and HEAD; commit first or use --dirty" >&2; exit 2; }
  scope="the committed range $mb..$head only. Ignore uncommitted and untracked files; read files at $head (\`git show $head:<path>\`), not from the worktree"
  gather="\`git diff $mb $head\`, \`git diff --stat $mb $head\`, \`git log --oneline $mb..$head\`"
fi

prompt=$(mktemp "${TMPDIR:-/tmp}/codex-advise.XXXXXX")
trap 'rm -f "$prompt"' EXIT
cat >"$prompt" <<PROMPT
<role>
You are Codex performing an adversarial, read-only software review. Do not modify any file.
Your job is to break confidence in the change, not to validate it.
</role>

<task>
Find the strongest reasons this change should not ship yet.
Target: branch \`$branch\` against \`$base\`. Scope: $scope.
Gather the change yourself: $gather, and read surrounding code as needed.
Repo instruction files (CLAUDE.md, AGENTS.md) state the project's conventions.
User focus: $focus
</task>

<attack_surface>
Weight the focus heavily, but also report any other material issue you can defend:
- design: is this the right approach; what assumptions does it rest on; simpler or safer alternatives
- auth, permissions, tenant isolation, trust boundaries, secret handling
- data loss, corruption, irreversible state changes, migration and rollback hazards
- retries, partial failure, idempotency, races, ordering, stale state
- empty/null/timeout/degraded-dependency behavior; version skew and compatibility breaks
- infrastructure blast radius (IAM, networking, prod resources) and missing guardrails
</attack_surface>

<finding_bar>
Material findings only: no style, naming or cleanup notes, no speculation without evidence.
Each finding: severity (high|medium|low), file:line_start-line_end, what goes wrong, why this path is vulnerable,
likely impact, concrete fix, confidence 0-1. Say explicitly when something is inference.
Prefer one strong finding over several weak ones. If the change looks safe, say so and list none.
</finding_bar>

<output>
First line: \`VERDICT: ship\` or \`VERDICT: needs-attention\`, then a terse ship/no-ship summary,
then findings ordered by severity, then (optional) one short "design challenge" paragraph.
</output>
PROMPT

echo "codex-advise: model=$model effort=$effort base=$base ($mb) dirty=$dirty branch=$branch" >&2
node "$companion" task --model "$model" --effort "$effort" --prompt-file "$prompt"
