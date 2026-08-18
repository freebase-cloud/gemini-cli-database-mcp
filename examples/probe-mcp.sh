#!/usr/bin/env bash
# Requires a freebase.cloud connection. Create one free at https://freebase.cloud
# Handshake with a freebase.cloud MCP endpoint using nothing but curl and jq.
#
#   export FREEBASE_MCP_URL="https://freebase.cloud/api/mcp/YOUR_TOKEN"
#   ./examples/probe-mcp.sh
#   ./examples/probe-mcp.sh --sql "SELECT count() FROM meteor_events"
#
# Without --sql it initialises, lists tools and stops. With --sql it additionally
# runs the statement through <connection>_query and prints whatever comes back.
#
# Requires: bash, curl, jq. Nothing from npm or pip.

set -euo pipefail

SPEC="2026-07-28"
: "${FREEBASE_MCP_URL:?export FREEBASE_MCP_URL first (Settings -> MCP -> New Token)}"

command -v jq >/dev/null 2>&1 || { echo "jq is required: https://jqlang.github.io/jq/" >&2; exit 3; }

HEADER_FILE=$(mktemp)
SESSION=""
trap 'rm -f "$HEADER_FILE"' EXIT

# post <json>  -> prints the decoded JSON-RPC message on stdout
post() {
  local payload="$1" body content_type
  local -a headers=(
    -H "Content-Type: application/json"
    -H "Accept: application/json, text/event-stream"
    -H "MCP-Protocol-Version: ${SPEC}"
  )
  [ -n "$SESSION" ] && headers+=(-H "Mcp-Session-Id: ${SESSION}")

  body=$(curl -sS --fail-with-body -D "$HEADER_FILE" "${headers[@]}" \
               --data "$payload" "$FREEBASE_MCP_URL") || {
    echo "request failed:" >&2
    echo "$body" | head -c 400 >&2
    exit 1
  }

  if [ -z "$SESSION" ]; then
    SESSION=$(tr -d '\r' < "$HEADER_FILE" | awk 'tolower($1) == "mcp-session-id:" { print $2 }')
  fi
  content_type=$(tr -d '\r' < "$HEADER_FILE" | awk 'tolower($1) == "content-type:" { print $2 }')

  if [[ "$content_type" == *"text/event-stream"* ]]; then
    # Take the first SSE data frame; that is the response to our single request.
    echo "$body" | sed -n 's/^data: *//p' | head -n 1
  else
    echo "$body"
  fi
}

rpc() {  # rpc <id> <method> <params-json>
  post "$(jq -nc --argjson id "$1" --arg m "$2" --argjson p "$3" \
          '{jsonrpc:"2.0", id:$id, method:$m, params:$p}')"
}

notify() {  # notify <method>
  post "$(jq -nc --arg m "$1" '{jsonrpc:"2.0", method:$m, params:{}}')" >/dev/null
}

die_on_error() {
  local message="$1"
  if echo "$message" | jq -e 'has("error")' >/dev/null; then
    echo "server error: $(echo "$message" | jq -r '.error.message')" >&2
    exit 1
  fi
}

# ---------------------------------------------------------------- initialize

INIT=$(rpc 1 initialize "$(jq -nc --arg v "$SPEC" \
  '{protocolVersion:$v, capabilities:{}, clientInfo:{name:"gemini-cli-probe", version:"1.0.0"}}')")
die_on_error "$INIT"
notify notifications/initialized

echo "server    $(echo "$INIT" | jq -r '.result.serverInfo.name // "?"') $(echo "$INIT" | jq -r '.result.serverInfo.version // ""')"
echo "protocol  $(echo "$INIT" | jq -r '.result.protocolVersion // "?"')"
[ -n "$SESSION" ] && echo "session   ${SESSION}"

# ---------------------------------------------------------------- tools/list

TOOLS=$(rpc 2 tools/list '{}')
die_on_error "$TOOLS"

COUNT=$(echo "$TOOLS" | jq '.result.tools | length')
if [ "$COUNT" -eq 0 ]; then
  echo
  echo "No tools exposed. The token works but no connection is bound to it."
  exit 1
fi

echo
echo "tools ($COUNT)"
echo "$TOOLS" | jq -r '.result.tools[] | "  \(.name)"'

PREFIX=$(echo "$TOOLS" | jq -r '[.result.tools[].name | select(endswith("_query"))][0] // ""' | sed 's/_query$//')
[ -n "$PREFIX" ] && echo -e "\nconnection prefix: ${PREFIX}"

# ---------------------------------------------------------------- optional query

if [ "${1:-}" = "--sql" ]; then
  STATEMENT="${2:?usage: probe-mcp.sh --sql \"SELECT 1\"}"
  [ -n "$PREFIX" ] || { echo "no *_query tool available" >&2; exit 1; }

  echo
  echo "running: ${STATEMENT}"
  RESULT=$(rpc 3 tools/call "$(jq -nc --arg n "${PREFIX}_query" --arg q "$STATEMENT" \
            '{name:$n, arguments:{query:$q}}')")
  die_on_error "$RESULT"
  echo "$RESULT" | jq -r '.result.content[]? | select(.type=="text") | .text'
fi
