#!/usr/bin/env bash
# docs/mcp-observability.md, "Metrics": agentgateway_mcp_requests_total and its labels, what
# lands only in agentgateway_requests_total, and the tool_error custom label.
set -uo pipefail
. "$(dirname "$0")/../helpers/lib-obs.sh"
obs_require_env
A="${TMPDIR:-/tmp}/obs-metrics.$$"
trap 'rm -f "$A" "$OBS_BODY"' EXIT
T="team=\"${OBS_RUN}\""
MR=agentgateway_mcp_requests_total
R='route="agentgateway-system/obs-mcp"'

echo "== traffic (run tag ${OBS_RUN}) =="
obs_mcp_traffic
obs_scrape "$A" || { echo "✗ could not scrape :15020/metrics"; exit 1; }
[ "$OBS_FAIL" -eq 0 ] && ok "all MCP requests returned the expected status"

one() {  # one <description> <labels...>: exactly one request counted
  local what="$1"; shift
  local v; v=$(obs_sum "$A" $MR "$T" "$R" "$@")
  if [ "$v" = 1 ]; then ok "$what"; else bad "${what}: count ${v}, expected 1"; fi
}

echo "== ${MR} labels =="
one "tools/call echo: resource_type=tool, server=<target>, resource=<tool>" \
    'method="tools/call"' 'resource_type="tool"' 'server="everything"' 'resource="echo"'
one "tools/list: resource_type and server are both unknown" \
    'method="tools/list"' 'resource_type="unknown"' 'server="unknown"' 'resource="unknown"'
one "prompts/get: resource_type=prompt" 'method="prompts/get"' 'resource_type="prompt"' 'resource="simple-prompt"'
one "resources/read: resource_type=resource, resource=<uri>" \
    'method="resources/read"' 'resource_type="resource"' "resource=\"${OBS_RESOURCE_URI}\""
one "a tool that does not exist is recorded by name (no cap on patch.2)" "resource=\"no-such-${OBS_RUN}\""
if grep -F "$T" "$A" | grep "^${MR}{" | grep -q 'outcome='; then
  bad "an MCP series carries an outcome label; the cheatsheet says that arrives in 2026.11.1"
else ok "no outcome label on 2026.7.1"; fi

echo "== tool failures =="
# The only 4xx on /obs-mcp is the deliberate session-less request (reason=MCP).
bad4=$(grep -F "$T" "$A" | grep '^agentgateway_requests_total{' | grep -F "$R" | grep 'status="[45]' | grep -vc 'reason="MCP"')
if [ "$bad4" = 0 ]; then ok "the failed tool call is an HTTP 200: no other 4xx/5xx in agentgateway_requests_total"
else bad "agentgateway_requests_total has ${bad4} unexpected 4xx/5xx series on /obs-mcp for this run"; fi
one "custom label tool_error=\"true\" on the failed call" 'resource="get-sum"' 'tool_error="true"'
one "tool_error=\"unknown\" on the successful call"         'resource="echo"' 'tool_error="unknown"'

echo "== rejected by the MCP layer =="
v=$(obs_sum "$A" agentgateway_requests_total "$T" "$R" 'status="400"' 'reason="MCP"')
if [ "$v" = 1 ]; then ok "a request without a session: 400 with reason=\"MCP\""
else bad "no 400 reason=MCP series for the session-less request (count ${v})"; fi

echo "== rejected before the MCP layer =="
v=$(obs_sum "$A" agentgateway_requests_total "$T" 'route="agentgateway-system/obs-mcp-auth"' \
      'status="401"' 'reason="JwtAuth"' 'protocol="http"' 'backend="unknown"')
if [ "$v" = 1 ]; then ok "401 counted with protocol=\"http\", backend=\"unknown\", reason=\"JwtAuth\""
else bad "no 401 series with protocol=http backend=unknown reason=JwtAuth (count ${v})"; fi
v=$(obs_sum "$A" $MR "$T" 'route="agentgateway-system/obs-mcp-auth"' 'method="initialize"')
if [ "$v" = 1 ]; then ok "only the authenticated initialize reaches ${MR}"
else bad "${MR} counted ${v} initialize calls on /obs-mcp-auth, expected 1 (the rejected one must not count)"; fi

obs_finish mcp-metrics
