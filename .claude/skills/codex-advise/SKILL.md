---
name: codex-advise
description: Run an advisory adversarial Codex review (GPT, via the codex plugin) of the current branch before it goes into a PR, then triage the findings. Use only when the user has opted in for this task (asked in the plan or with AskUserQuestion, per the "Advisory Codex review" rule in CLAUDE.md) or explicitly asks for a Codex review / second opinion.
---

# Advisory Codex review

Read-only second opinion from a different model family. Codex never edits files here; you fix or rebut.

## Run

From the repo worktree, after the work is committed, before the PR is opened:

```bash
~/.claude/skills/codex-advise/advise.sh --tier <standard|high-risk> [--base <target-branch>] "<focus text>"
```

- Launch with Bash `run_in_background: true`. It takes minutes; you get notified when it exits. Don't poll.
- Scope is the committed range `merge-base..HEAD`, i.e. what the PR ships; uncommitted and untracked files are ignored (a dirty tree gets a warning). `--dirty` reviews the live worktree instead; use it only when there's deliberately nothing committed yet, and mention it when asking for opt-in since local edits get sent too.
- `--tier standard` → `gpt-6.2-sol`, `--tier high-risk` → `gpt-6.3-astra`; effort is `high` for both. Override with `--model` / `--effort` (max `xhigh`) only if the user says so.
- `--base` defaults to `origin/HEAD` and fails if that isn't set. Pass the PR's target branch (e.g. `develop`); a bare branch name is resolved to `origin/<name>` when that exists, same as `sg-pr`.
- Focus text: name the risk areas you know about and the design choices you're least sure of (one or two sentences). Don't argue for the change in it.
- It uses the plugin's task runtime because `/codex:review` and `/codex:adversarial-review` can't be invoked by the model and don't take `--effort`. The job also shows up in `/codex:status`.

## Triage

Codex's output is a claim, not a verdict. For each finding:

1. Read the cited lines yourself and decide: **valid** (fix it), **partly valid** (fix the real part), or **not valid** (one-line reason grounded in the code).
2. Fix valid findings in the same branch; re-run tests that cover them.
3. Re-run the review only if fixes were substantial (new design, not a guard or two), and only once.

Report to the user before the PR step: verdict line, then a short table: finding → decision → what changed / why not. Raw Codex output is in the command's stdout; don't paste it whole unless asked.

## Failure

If the script fails (codex not logged in, plugin missing, usage limit), say so with the error and continue to the PR step only if the user agrees; don't silently skip. Suggest `! codex login` or `/codex:setup` as relevant.
