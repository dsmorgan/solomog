#!/usr/bin/env bash
# docs/llm-observability.md, "Logs": the default fields and the CEL fields, read off the access
# log lines this run produced. Each request is found by a prompt that is unique to the run.
set -uo pipefail
. "$(dirname "$0")/../helpers/lib-obs.sh"
obs_require_env
L="${TMPDIR:-/tmp}/obs-logs.$$"
trap 'rm -f "$L" "$OBS_BODY"' EXIT

echo "== traffic (run tag ${OBS_RUN}) =="
obs_llm_traffic
obs_logs "$L" 9 || { echo "✗ no access log lines carry obs.team=\"${OBS_RUN}\" -- is obs-telemetry attached?"; exit 1; }
ok "$(wc -l < "$L" | tr -d ' ') access log lines for this run"

line_for() { grep -F "$1" "$L" | head -1; }
# expect <what> <line> <substring...>: every substring must appear in the line
expect() {
  local what="$1" line="$2"; shift 2
  [ -n "$line" ] || { bad "${what}: no log line found"; return; }
  local s missing=""
  for s in "$@"; do case "$line" in *"$s"*) ;; *) missing="${missing} [${s}]" ;; esac; done
  if [ -z "$missing" ]; then ok "${what}"; else bad "${what}: missing${missing}"; fi
}
# expect_absent <what> <line> <substring>
expect_absent() {
  case "$2" in *"$3"*) bad "$1: found [$3]" ;; *) ok "$1" ;; esac
}

plain=$(line_for "hello ${OBS_RUN}")
stream=$(line_for "stream ${OBS_RUN}")
tools=$(line_for "weather ${OBS_RUN}")
embed=$(grep -F 'gen_ai.request.model=obs-embed' "$L" | head -1)
fail=$(grep -F 'gen_ai.request.model=obs-fail' "$L" | head -1)
unpriced=$(grep -F "gen_ai.request.model=obs-unpriced-${OBS_RUN}" "$L" | head -1)
guard=$(grep -F 'reason=Guardrail' "$L" | head -1)

echo "== default fields =="
expect "operation, provider, both models" "$plain" \
  'gen_ai.operation.name=chat' 'gen_ai.provider.name=openai' \
  'gen_ai.request.model=obs-model' 'gen_ai.response.model=obs-model-2026-01-01'
expect "token counts (input includes the 10 cached, as OpenAI reports it)" "$plain" \
  'gen_ai.usage.input_tokens=42' 'gen_ai.usage.output_tokens=7' 'gen_ai.usage.cache_read.input_tokens=10'
expect "request parameters the client set" "$plain" 'gen_ai.request.temperature=0.5' 'gen_ai.request.max_tokens=50'
expect "realized cost (priced model)" "$plain" 'agw.ai.usage.cost.total=0.000051'
expect "trace correlation" "$plain" 'trace.id=' 'span.id='
expect_absent "unpriced model: no agw.ai.usage.cost.total at all (not 0)" "$unpriced" 'agw.ai.usage.cost.total'
expect "embeddings: the log field reports the real operation" "$embed" 'gen_ai.operation.name=embeddings' 'gen_ai.usage.input_tokens=5'
expect "upstream failure: the status is logged" "$fail" 'http.status=500'
# The metric labels this reason="Upstream"; the log line carries `reason` only when the gateway
# itself rejected the request (as in the guardrail line next).
expect_absent "upstream failure: no reason field in the log" "$fail" 'reason='
expect "guardrail rejection: reason and error" "$guard" 'http.status=403' 'reason=Guardrail' 'error='

echo "== fields added with CEL =="
expect "llm.toolCalls (from the example policy)" "$tools" 'llm.tool_calls=[{' '"name": "get_weather"' '"city": "Paris"'
expect "llm.timeToFirstToken on a streamed request" "$stream" 'llm.time_to_first_token='
expect "llm.timePerOutputToken on a streamed request" "$stream" 'obs.llm.time_per_output_token='
expect_absent "llm.timeToFirstToken omitted on a non-streamed request" "$plain" 'llm.time_to_first_token='
expect "llm.prompt and llm.completion" "$plain" "obs.llm.prompt=[{\"role\": \"user\", \"content\": \"hello ${OBS_RUN}\"}]" 'obs.llm.completion=["obs-canary reply"]'
expect "llm.cost and llm.costRates" "$plain" 'obs.llm.cost={"total": 5.1e-5' 'obs.llm.cost_rates={"input": 1.0, "output": 2.0, "cacheRead": 0.5}'
expect "llm.cachedInputTokens" "$plain" 'obs.llm.cached_input_tokens=10'
expect_absent "llm.reasoningTokens omitted when the provider reports none" "$plain" 'obs.llm.reasoning_tokens='
expect_absent "caller (jwt.sub) omitted on a request without a token" "$plain" 'caller='

obs_finish llm-logs
