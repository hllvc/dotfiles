#!/usr/bin/env bash
#
# cmcp — start Claude Code with selected MCP servers opted in for one session.
#
# The claude() wrapper loads no MCP servers (allowedMcpServers: []); cmcp
# builds the same --settings with the named servers allowed instead.
#
# Usage: cmcp [-a] [-c] [-l] [-r] [-h] <server>... [-- <claude args>]
#        cmcp add|add-json [<claude mcp add flags>] <name> ...
#        cmcp rm [-s <scope>] <name>
#   server   a short alias, any claude.ai connector by name slug (see -l;
#            "Google Drive" -> google-drive), or a user-added server name
#   -a       all: every remote server (serverUrl "*") plus every configured
#            server by name (user scope, this project, .mcp.json)
#   -c       check only: run `claude mcp list` with the same allowlist
#   -l       list short aliases and discovered claude.ai connectors
#   -r       rediscover claude.ai connectors (also automatic on an unknown name)
#   -n       print every pickable name (aliases, connectors, configured servers)
#   -h       help
#
# Subcommands (config only, run the bare binary so the empty allowlist from
# the claude() wrapper doesn't reject them as "enterprise policy"):
#   add        claude mcp add, user scope unless -s/--scope is given
#   add-json   claude mcp add-json, same scope default
#   rm         claude mcp remove
#
# Examples:
#   cmcp notion                 # Notion connector only
#   cmcp notion slack -- -c     # Notion + Slack, continue last session
#   cmcp testapi                # user-added server, matched by name
#   cmcp -c figma               # check what would load
#   cmcp clickhouse google-drive # any connector, by name slug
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
servers=()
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
    -a|--all) all=true ;;
    -c|--check) check=true ;;
    --) shift; break ;;
    -*) echo "cmcp: unknown option: $1" >&2; usage >&2; exit 1 ;;
    *) servers+=("$1") ;;
  esac
  shift
done

if (( ${#servers[@]} == 0 )) && [[ "$all" != true ]]; then
  echo "cmcp: name at least one server" >&2
  usage >&2
  exit 1
fi

entries=()
if [[ "$all" == true ]]; then
  entries+=('{"serverUrl":"*"}')
  while IFS= read -r name; do
    [[ "$name" =~ ^[A-Za-z0-9_-]+$ ]] \
      && entries+=("$(jq -cn --arg n "$name" '{serverName: $n}')")
  done < <(configured | sort -u)
fi
for server in ${servers[@]+"${servers[@]}"}; do
  key="${server,,}"
  url="${CONNECTORS[$key]:-}"
  [[ -n "$url" ]] || url="$(cached_url "$(slug "$server")")"
  # Unknown name that isn't a configured server either: the connector may be
  # new, so rediscover once before falling back to a plain server name.
  if [[ -z "$url" && "$refreshed" != true ]] \
    && ! configured | grep -qxF -- "$server"; then
    refresh
    url="$(cached_url "$(slug "$server")")"
  fi
  if [[ -n "$url" ]]; then
    entries+=("$(jq -cn --arg u "$url" '{serverUrl: $u}')")
  elif [[ "$server" =~ ^[A-Za-z0-9_-]+$ ]]; then
    while IFS= read -r entry; do
      entries+=("$entry")
    done < <(name_entries "$server")
  else
    echo "cmcp: '$server' is not a known connector (see -l) or a valid server name" >&2
    exit 1
  fi
done

settings="$("$HOME/.shell/scripts/unloaded/claude-settings.sh" "${entries[@]}")"

if [[ "$check" == true ]]; then
  exec claude --settings "$settings" mcp list
fi

# Record what this session was started with, for claude-pane.sh (prefix+C-r):
# exec keeps this pid, and the start time guards against pid reuse.
args_used="${servers[*]-}"
[[ "$all" != true ]] || args_used="-a $args_used"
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
