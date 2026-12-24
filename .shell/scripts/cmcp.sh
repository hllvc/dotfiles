#!/usr/bin/env bash
#
# cmcp — start Claude Code with the default MCP servers plus any named ones.
#
# The claude() wrapper takes its --settings from `cmcp -p`, so a plain `claude`
# loads DEFAULTS (below). cmcp adds named servers on top, -x leaves defaults
# out, -0 drops them all. Changing the set means restarting the session.
#
# Usage: cmcp [-0] [-x <server>]... [-a] [-c] [-d] [-p] <server>... [-- <claude args>]
#        cmcp -l | -n | -r | -h
#        cmcp add|add-json [<claude mcp add flags>] <name> ...
#        cmcp rm [-s <scope>] <name>
#   server   a short alias, any claude.ai connector by name slug (see -l;
#            "Google Drive" -> google-drive), or a user-added server name
#   -0       no defaults: only the servers named
#   -x name  leave out a default (repeatable; a name or pattern from -d)
#   -a       all: every remote server (serverUrl "*") plus every configured
#            server by name (user scope, this project, .mcp.json)
#   -c       check only: run `claude mcp list` with the same allowlist
#   -d       print the server names this command line would load
#   -p       print the --settings JSON (what the claude() wrapper uses)
#   -l       list short aliases and discovered claude.ai connectors
#   -r       rediscover claude.ai connectors (also automatic on an unknown name)
#   -n       print every pickable name (aliases, connectors, configured servers)
#   -h       help
#
# Subcommands (config only, run the bare binary so the allowlist from the
# claude() wrapper doesn't reject them as "enterprise policy"):
#   add        claude mcp add, user scope unless -s/--scope is given
#   add-json   claude mcp add-json, same scope default
#   rm         claude mcp remove
#
# Examples:
#   cmcp                        # defaults only (same as plain claude)
#   cmcp notion                 # defaults + Notion
#   cmcp notion -- -c           # defaults + Notion, continue last session
#   cmcp -0 figma               # Figma only
#   cmcp -x slack -x gmail      # defaults without Slack and Gmail
#   cmcp -x 'StackGuardian-*'   # defaults without the StackGuardian orgs
#   cmcp -c figma               # check what would load
#   cmcp -d                     # print the defaults
#   cmcp -a                     # everything
#   cmcp add foo -- npx -y foo-mcp
#   cmcp add --transport http bar https://example.com/mcp
#   cmcp rm foo

set -eo pipefail

# claude.ai connectors must match by URL: their names ("claude.ai Notion")
# contain spaces and dots, which serverName entries reject silently.
declare -A CONNECTORS=(
  [notion]="https://mcp.notion.com/*"
  [slack]="https://mcp.slack.com/*"
  [fathom]="https://api.fathom.ai/*"
  [figma]="https://mcp.figma.com/*"
  [docs]="https://api.anthropic.com/v1/pages/*"
  [gdrive]="https://drivemcp.googleapis.com/*"
  [gcal]="https://calendarmcp.googleapis.com/*"
  [aws]="https://aws-mcp.*.api.aws/*"
  [granola]="https://mcp.granola.ai/*"
  [gdocs]="https://docsmcp.googleapis.com/*"
  [gsheets]="https://sheetsmcp.googleapis.com/*"
  [gslides]="https://slidesmcp.googleapis.com/*"
  [gmail]="https://gmailmcp.googleapis.com/*"
  [jam]="https://mcp.jam.dev/*"
)

# Loaded in every session (the claude() wrapper and cmcp) unless -0 or -x.
# Names as `cmcp -n` prints them; a * pattern matches configured server names.
# A default that is signed out or no longer configured is skipped with a note.
DEFAULTS=(
  claude-docs microsoft-365 slack gmail
  yogurt fathom granola meetings clickhouse
  linear-server dew 'StackGuardian-*'
)

usage() {
  awk 'NR > 2 && /^#/ { sub(/^# ?/, ""); print; next } NR > 2 { exit }' "$0"
}

# Every claude.ai connector, discovered with `claude mcp list` and cached as
# "<slug>\t<name>\t<url>" lines. The slug is the connector name lowercased
# with non-alphanumerics folded to "-" ("Google Drive" -> google-drive).
CACHE="${XDG_CACHE_HOME:-$HOME/.cache}/cmcp/connectors.tsv"
refreshed=false

slug() {
  local s="${1,,}"
  s="$(printf '%s' "$s" | LC_ALL=C sed -E 's/[^a-z0-9]+/-/g; s/^-+|-+$//g')"
  printf '%s' "$s"
}

refresh() {
  local settings line name url tmp
  echo "cmcp: discovering claude.ai connectors (claude mcp list)…" >&2
  settings="$("$HOME/.shell/scripts/unloaded/claude-settings.sh" '{"serverUrl":"*"}')"
  mkdir -p "$(dirname "$CACHE")"
  tmp="$(mktemp "$CACHE.XXXXXX")"
  while IFS= read -r line; do
    [[ "$line" =~ ^claude\.ai\ (.+):\ (https?://[^ ]+)\ -\ (.*)$ ]] || continue
    name="${BASH_REMATCH[1]}"; url="${BASH_REMATCH[2]}"
    # Connectors never signed in to can't load; leave them out. Signing in to
    # one later is picked up by the refresh on an unknown name (or -r).
    [[ "${BASH_REMATCH[3]}" != *"Needs authentication"* ]] || continue
    printf '%s\t%s\t%s\n' "$(slug "$name")" "$name" "$url" >>"$tmp"
  done < <(claude --settings "$settings" mcp list 2>/dev/null || true)
  if [[ -s "$tmp" ]]; then
    sort -u "$tmp" -o "$CACHE"
    rm -f "$tmp"
  else
    rm -f "$tmp"
    echo "cmcp: found no claude.ai connectors; cache left as it was" >&2
  fi
  refreshed=true
}

# URL pattern of a cached connector by slug, empty if none.
cached_url() {
  [[ -f "$CACHE" ]] || return 0
  awk -F '\t' -v s="$1" '$1 == s { print $3 "*"; exit }' "$CACHE"
}

list() {
  local name
  [[ -f "$CACHE" ]] || refresh
  echo "Short aliases:"
  for name in $(printf '%s\n' "${!CONNECTORS[@]}" | sort); do
    printf '  %-20s %s\n' "$name" "${CONNECTORS[$name]}"
  done
  echo "claude.ai connectors signed in to (cache: $CACHE, refresh with -r):"
  [[ ! -f "$CACHE" ]] || awk -F '\t' '{ printf "  %-20s %s (%s)\n", $1, $3, $2 }' "$CACHE"
}

# Names of every configured server: user scope, this project in
# ~/.claude.json, and the project's .mcp.json.
configured() {
  local top
  top="$(git rev-parse --show-toplevel 2>/dev/null || true)"
  jq -r --arg pwd "$PWD" --arg top "$top" '
    (.mcpServers // {} | keys[]),
    (.projects[$pwd].mcpServers // {} | keys[]),
    (.projects[$top].mcpServers // {} | keys[])' ~/.claude.json 2>/dev/null || true
  if [[ -n "$top" && -f "$top/.mcp.json" ]]; then
    jq -r '.mcpServers // {} | keys[]' "$top/.mcp.json" 2>/dev/null || true
  fi
}

# URL of a configured remote server, empty for stdio ones. Same sources as
# configured().
server_url() {
  local top
  top="$(git rev-parse --show-toplevel 2>/dev/null || true)"
  {
    jq -r --arg n "$1" --arg pwd "$PWD" --arg top "$top" '
      (.mcpServers[$n].url // empty),
      (.projects[$pwd].mcpServers[$n].url // empty),
      (.projects[$top].mcpServers[$n].url // empty)' ~/.claude.json 2>/dev/null || true
    if [[ -n "$top" && -f "$top/.mcp.json" ]]; then
      jq -r --arg n "$1" '.mcpServers[$n].url // empty' "$top/.mcp.json" 2>/dev/null || true
    fi
  } | head -n 1
}

# Allowlist entries for a server by name. Remote servers also get their URL:
# once the list holds any serverUrl entry, a remote server must match by URL
# and serverName alone no longer lets it through.
name_entries() {
  local url
  jq -cn --arg n "$1" '{serverName: $n}'
  url="$(server_url "$1")"
  [[ -z "$url" ]] || jq -cn --arg u "$url" '{serverUrl: $u}'
}

# Default names with patterns expanded against configured servers.
default_names() {
  local d n
  local -a conf
  mapfile -t conf < <(configured | sort -u)
  for d in "${DEFAULTS[@]}"; do
    if [[ "$d" == *'*'* ]]; then
      for n in ${conf[@]+"${conf[@]}"}; do
        [[ "$n" == $d ]] && printf '%s\n' "$n"
      done
    else
      printf '%s\n' "$d"
    fi
  done
}

# Append the allowlist entries for one server to entries[]. A default (second
# arg "default") that resolves to nothing is skipped with a note instead of
# failing, and only rebuilds the connector cache when there is none yet.
resolve() {
  local server="$1" mode="${2:-}" url entry known=false
  url="${CONNECTORS[${server,,}]:-}"
  [[ -n "$url" ]] || url="$(cached_url "$(slug "$server")")"
  configured | grep -qxF -- "$server" && known=true
  # Unknown name that isn't a configured server either: the connector may be
  # new, so rediscover once before falling back to a plain server name.
  if [[ -z "$url" && "$known" != true && "$refreshed" != true ]] \
    && [[ "$mode" != default || ! -f "$CACHE" ]]; then
    refresh
    url="$(cached_url "$(slug "$server")")"
  fi
  if [[ -n "$url" ]]; then
    entries+=("$(jq -cn --arg u "$url" '{serverUrl: $u}')")
    names+=("$server")
  elif [[ "$mode" == default && "$known" != true ]]; then
    echo "cmcp: default '$server' is not signed in or configured; skipped" >&2
  elif [[ "$server" =~ ^[A-Za-z0-9_-]+$ ]]; then
    while IFS= read -r entry; do
      entries+=("$entry")
    done < <(name_entries "$server")
    names+=("$server")
  else
    echo "cmcp: '$server' is not a known connector (see -l) or a valid server name" >&2
    exit 1
  fi
}

# Config-only subcommands go straight to the binary (no --settings).
has_scope() {
  local a
  for a in "$@"; do
    case "$a" in
      --) return 1 ;;  # the rest is the server's own command
      -s|--scope|--scope=*) return 0 ;;
    esac
  done
  return 1
}
case "${1:-}" in
  add|add-json)
    sub="$1"; shift
    has_scope "$@" || set -- -s user "$@"
    exec claude mcp "$sub" "$@" ;;
  rm|remove)
    shift
    exec claude mcp remove "$@" ;;
esac

all=false
check=false
mode=run
nodefaults=false
servers=()
excludes=()
while (( $# )); do
  case "$1" in
    -h|--help) usage; exit 0 ;;
    -l|--list) list; exit 0 ;;
    -r|--refresh) refresh; list; exit 0 ;;
    -n|--names)
      {
        printf '%s\n' "${!CONNECTORS[@]}"
        [[ ! -f "$CACHE" ]] || cut -f 1 "$CACHE"
        configured
      } | sort -u
      exit 0 ;;
    -0|--no-defaults) nodefaults=true ;;
    -x|--exclude)
      [[ -n "${2:-}" ]] || { echo "cmcp: -x needs a server name" >&2; exit 1; }
      excludes+=("$2"); shift ;;
    -a|--all) all=true ;;
    -c|--check) check=true ;;
    -d|--defaults) mode=names ;;
    -p|--print-settings) mode=settings ;;
    --) shift; break ;;
    -*) echo "cmcp: unknown option: $1" >&2; usage >&2; exit 1 ;;
    *) servers+=("$1") ;;
  esac
  shift
done

entries=()
names=()
if [[ "$nodefaults" != true ]]; then
  mapfile -t defaults < <(default_names)
  for x in ${excludes[@]+"${excludes[@]}"}; do
    hit=false
    for name in ${defaults[@]+"${defaults[@]}"}; do
      [[ "${name,,}" != ${x,,} ]] || hit=true
    done
    [[ "$hit" == true ]] || echo "cmcp: -x '$x' matches no default (see -d)" >&2
  done
  for name in ${defaults[@]+"${defaults[@]}"}; do
    skip=false
    for x in ${excludes[@]+"${excludes[@]}"}; do
      [[ "${name,,}" != ${x,,} ]] || skip=true
    done
    [[ "$skip" == true ]] || resolve "$name" default
  done
fi
if [[ "$all" == true ]]; then
  entries+=('{"serverUrl":"*"}')
  while IFS= read -r name; do
    [[ "$name" =~ ^[A-Za-z0-9_-]+$ ]] \
      && entries+=("$(jq -cn --arg n "$name" '{serverName: $n}')")
  done < <(configured | sort -u)
fi
for server in ${servers[@]+"${servers[@]}"}; do
  resolve "$server"
done

if [[ "$mode" == names ]]; then
  [[ "$all" != true ]] || echo "-a (every server)"
  (( ${#names[@]} == 0 )) || printf '%s\n' "${names[@]}" | awk '!seen[$0]++'
  exit 0
fi

settings="$("$HOME/.shell/scripts/unloaded/claude-settings.sh" ${entries[@]+"${entries[@]}"})"

if [[ "$mode" == settings ]]; then
  printf '%s\n' "$settings"
  exit 0
fi

if [[ "$check" == true ]]; then
  exec claude --settings "$settings" mcp list
fi

# Record what this session was started with, for claude-pane.sh (prefix+C-r):
# exec keeps this pid, and the start time guards against pid reuse.
# Shell-quoted, so a -x pattern survives being typed back in.
used=()
[[ "$nodefaults" != true ]] || used+=(-0)
for x in ${excludes[@]+"${excludes[@]}"}; do used+=(-x "$x"); done
[[ "$all" != true ]] || used+=(-a)
used+=(${servers[@]+"${servers[@]}"})
args_used=
for a in ${used[@]+"${used[@]}"}; do args_used+="$(printf '%q' "$a") "; done
# Third line: the claude args after --, shell-quoted, minus the session pick
# (claude-pane.sh adds its own --resume <id>), e.g. --plugin-dir <path>.
extra=()
pass=("$@")
for (( i = 0; i < ${#pass[@]}; i++ )); do
  case "${pass[i]}" in
    -c|--continue|--resume=*) ;;
    -r|--resume) [[ "${pass[i+1]:-}" == -* ]] || i=$((i + 1)) ;;
    *) extra+=("$(printf '%q' "${pass[i]}")") ;;
  esac
done
mkdir -p "$HOME/.claude/cmcp"
printf '%s\n%s\n%s\n' "$(ps -o lstart= -p $$)" "${args_used% }" "${extra[*]-}" >"$HOME/.claude/cmcp/$$"

exec claude --settings "$settings" "$@"
