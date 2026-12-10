#!/usr/bin/env bash
# docs/mcp-observability.md, "Logs": the default MCP fields and the CEL fields, including where a
# tool failure actually lands (mcp.tool.result, not mcp.tool.error).
set -uo pipefail
. "$(dirname "$0")/../helpers/lib-obs.sh"
obs_require_env
L="${TMPDIR:-/tmp}/obs-logs.$$"
trap 'rm -f "$L" "$OBS_BODY"' EXIT

echo "== traffic (run tag ${OBS_RUN}) =="
obs_mcp_traffic
obs_logs "$L" 10 || { echo "✗ no access log lines carry obs.team=\"${OBS_RUN}\""; exit 1; }
ok "$(wc -l < "$L" | tr -d ' ') access log lines for this run"

expect() {
  local what="$1" line="$2"; shift 2
  [ -n "$line" ] || { bad "${what}: no log line found"; return; }
  local s missing=""
  for s in "$@"; do case "$line" in *"$s"*) ;; *) missing="${missing} [${s}]" ;; esac; done
  if [ -z "$missing" ]; then ok "${what}"; else bad "${what}: missing${missing}"; fi
}
expect_absent() { case "$2" in *"$3"*) bad "$1: found [$3]" ;; *) ok "$1" ;; esac; }

echo_line=$(grep -F 'gen_ai.tool.name=echo' "$L" | head -1)
fail_line=$(grep -F 'gen_ai.tool.name=get-sum' "$L" | head -1)
list_line=$(grep -F 'mcp.method.name=tools/list' "$L" | head -1)
read_line=$(grep -F 'mcp.method.name=resources/read' "$L" | head -1)
prompt_line=$(grep -F 'mcp.method.name=prompts/get' "$L" | head -1)
auth_ok=$(grep -F 'route=agentgateway-system/obs-mcp-auth' "$L" | grep -F 'http.status=200' | head -1)
auth_401=$(grep -F 'route=agentgateway-system/obs-mcp-auth' "$L" | grep -F 'http.status=401' | head -1)
nosess=$(grep -F 'route=agentgateway-system/obs-mcp ' "$L" | grep -F 'http.status=400' | head -1)

echo "== default fields =="
expect "tools/call: method, target, resource type, tool, session" "$echo_line" \
  'protocol=mcp' 'mcp.method.name=tools/call' 'mcp.target=everything' 'mcp.resource.type=tool' \
  'gen_ai.tool.name=echo' 'mcp.session.id=' 'trace.id=' 'span.id='
expect "tools/list: method and session" "$list_line" 'mcp.method.name=tools/list' 'mcp.session.id='
expect "resources/read: resource type and URI" "$read_line" 'mcp.resource.type=resource' "mcp.resource.uri=${OBS_RESOURCE_URI}"
expect "prompts/get: method and target" "$prompt_line" 'mcp.method.name=prompts/get' 'mcp.target=everything'

echo "== fields added with CEL =="
expect "mcp.tool.arguments" "$echo_line" "mcp.tool.arguments={\"message\": \"canary-${OBS_RUN}\"}"
expect "mcp.tool.result on success" "$echo_line" "Echo: canary-${OBS_RUN}"
expect_absent "mcp.tool.result.isError omitted on success" "$echo_line" 'mcp.tool.is_error='

echo "== where a tool failure lands =="
expect "the failure is in mcp.tool.result as isError: true" "$fail_line" '"isError": true' 'http.status=200'
expect "mcp.tool.result.isError gives the flag alone" "$fail_line" 'mcp.tool.is_error=true'
expect_absent "mcp.tool.error stays unset for an isError result" "$fail_line" 'mcp.tool.error='

echo "== caller identity =="
expect "caller = jwt.sub on the authenticated route" "$auth_ok" 'caller=' 'obs-user'
expect_absent "caller omitted without a token" "$echo_line" 'caller='
expect "the 401 is logged with reason=JwtAuth" "$auth_401" 'reason=JwtAuth'
expect "a request without a session is logged with reason=MCP" "$nosess" 'reason=MCP'

obs_finish mcp-logs
