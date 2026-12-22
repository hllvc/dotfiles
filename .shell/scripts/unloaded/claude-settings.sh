#!/usr/bin/env bash
#
# claude-settings — the --settings JSON for interactive `claude` launches.
# Shared by the claude() wrapper in ~/.shell/functions and cmcp.sh.
#
# Usage: claude-settings.sh [<allowlist entry JSON>...]
#   No entries: allowedMcpServers is [], so the session loads no MCP servers.
#   Entries:    only those servers are allowed (cmcp builds them, defaults
#               included; the claude() wrapper calls this bare only if cmcp fails).
#
# Pins model/effort so every launch opens on opus/medium, whatever a /model
# switch last saved to ~/.claude/settings.json (--settings outranks it; an
# explicit --model on the command line still wins). The model alone doesn't cover
# resumed sessions, which keep the model they last ran on: ANTHROPIC_MODEL in
# ~/.claude/settings.json (env) does, for direct launches of the binary too.
#
# Also routes non-repo sessions on a side (~/.repos/<side> root or anywhere
# under its 00-artifacts, nested repos included) to that side's memory store.
#
# Anything that runs the claude binary directly (IDEs, other tools) skips
# this and gets every configured server.

set -eo pipefail

side=
case "$PWD/" in
  "$HOME/.repos/stackguardian/"|"$HOME/.repos/stackguardian/00-artifacts/"*) side=stackguardian ;;
  "$HOME/.repos/private/"|"$HOME/.repos/private/00-artifacts/"*) side=private ;;
esac

memory=
[[ -n "$side" ]] && memory="$HOME/.claude/projects/-Users-hllvc--repos-$side-00-artifacts/memory"

printf '%s\n' "$@" | jq -cs --arg mem "$memory" '
  {allowedMcpServers: map(select(. != null)), model: "opus", effortLevel: "medium"}
  + (if $mem == "" then {} else {autoMemoryDirectory: $mem} end)'
