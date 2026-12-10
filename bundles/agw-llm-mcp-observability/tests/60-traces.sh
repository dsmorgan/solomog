#!/usr/bin/env bash
# Both cheatsheets, "Traces": span names, the attributes spans carry, and the MCP child span. The
# bundle's collector prints every span to its stdout; no tracing backend is needed.
set -uo pipefail
. "$(dirname "$0")/../helpers/lib-obs.sh"
obs_require_env
S="${TMPDIR:-/tmp}/obs-spans.$$"
trap 'rm -f "$S" "$OBS_BODY"' EXIT

echo "== traffic (run tag ${OBS_RUN}) =="
obs_llm_traffic
obs_mcp_traffic
obs_spans "$S" || { echo "✗ no span with obs.team=${OBS_RUN} reached the collector -- is frontend.tracing on obs-telemetry the one in effect?"; exit 1; }
ok "spans for this run reached the collector"

mine=$(obs_span_blocks "$S" "obs.team: Str(${OBS_RUN})")
name_of() { printf '%s\n' "$1" | awk -F' : ' '/^ +Name +:/{print $2; exit}'; }
id_of()   { printf '%s\n' "$1" | awk -F' : ' '/^ +ID +:/{print $2; exit}'; }
has()     { case "$1" in *"$2"*) return 0 ;; *) return 1 ;; esac; }
pick()    { printf '%s\n' "$mine" | awk -v n="$1" '
              function flush() { if (blk != "" && index(blk, n)) { printf "%s", blk; done = 1 } blk = "" }
              $0 == "----" { if (!done) flush(); blk = ""; next } { blk = blk $0 "\n" } END { if (!done) flush() }'; }

echo "== LLM spans =="
tool=$(pick "gen_ai.tool_calls: Str(")
if [ -n "$tool" ]; then
  n=$(name_of "$tool")
  [ "$n" = "POST /obs-llm/*" ] && ok "LLM span name is method + route match: ${n}" || bad "LLM span name '${n}', expected 'POST /obs-llm/*'"
  for a in 'gen_ai.operation.name: Str(chat)' 'gen_ai.provider.name: Str(openai)' 'gen_ai.request.model: Str(obs-model)' \
           'gen_ai.response.model: Str(obs-model-2026-01-01)' 'gen_ai.usage.input_tokens: Int(42)' \
           'gen_ai.usage.output_tokens: Int(7)' 'agw.ai.usage.cost.total: Str(0.000051)' 'agw.ai.usage.cost.input: Str(' \
           'get_weather'; do
    has "$tool" "$a" && ok "LLM span carries ${a}" || bad "LLM span lacks ${a}"
  done
else
  bad "no LLM span with gen_ai.tool_calls (the example policy's tracing attribute)"
fi

echo "== MCP spans =="
req=$(pick "gen_ai.tool.name: Str(echo)")
if [ -n "$req" ]; then
  n=$(name_of "$req"); id=$(id_of "$req")
  [ "$n" = "POST /obs-mcp/*" ] && ok "MCP request span name is method + route match: ${n}" || bad "MCP request span name '${n}', expected 'POST /obs-mcp/*'"
  for a in 'mcp.method.name: Str(tools/call)' 'mcp.target: Str(everything)' 'mcp.session.id: Str(' 'protocol: Str(mcp)'; do
    has "$req" "$a" && ok "MCP request span carries ${a}" || bad "MCP request span lacks ${a}"
  done
  child=$(awk -v p="$id" '
            function flush() { if (blk != "" && index(blk, "Parent ID      : " p "\n")) printf "%s----\n", blk; blk = "" }
            $0 == "----" { flush(); next } { blk = blk $0 "\n" } END { flush() }' "$S")
  cn=$(name_of "$child")
  if [ "$cn" = "tools/call everything" ]; then ok "child span named after the MCP method and target: ${cn}"
  else bad "child span of ${id} is '${cn}', expected 'tools/call everything'"; fi
  if printf '%s\n' "$child" | grep -q -- '-> mcp\.'; then
    bad "the child span carries mcp.* attributes; the cheatsheet says they are on the request span"
  else ok "the child span carries no mcp.* attributes; they are on the request span"; fi
else
  bad "no MCP request span for tools/call echo"
fi

fail=$(pick "gen_ai.tool.name: Str(get-sum)")
if [ -n "$fail" ]; then
  has "$fail" 'mcp.tool.error:' && bad "the failed call's span carries mcp.tool.error" \
                                 || ok "mcp.tool.error stays unset on a tool failure (isError result)"
  has "$fail" 'mcp.tool.is_error: Str(true)' && ok "the example policy's mcp.tool.is_error is true on the failed call" \
                                              || bad "the failed call's span lacks mcp.tool.is_error: Str(true)"
else bad "no span for the failed get-sum call"; fi
auth=$(pick "caller: Str(obs-user)")
[ -n "$auth" ] && ok "caller = jwt.sub on the authenticated MCP span" || bad "no span with caller: Str(obs-user)"

obs_finish traces
