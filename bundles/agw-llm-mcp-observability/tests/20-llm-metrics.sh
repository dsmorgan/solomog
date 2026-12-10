#!/usr/bin/env bash
# docs/llm-observability.md, "Metrics": every metric in the table, the shared labels, and the
# 2026.7.1-specific notes, asserted with exact values from the deterministic mock.
set -uo pipefail
. "$(dirname "$0")/../helpers/lib-obs.sh"
obs_require_env
B="${TMPDIR:-/tmp}/obs-metrics-before.$$"; A="${TMPDIR:-/tmp}/obs-metrics-after.$$"
trap 'rm -f "$B" "$A" "$OBS_BODY"' EXIT
T="team=\"${OBS_RUN}\""
M='gen_ai_request_model="obs-model"'
R='route="agentgateway-system/obs-llm"'

obs_scrape "$B" || { echo "✗ could not scrape :15020/metrics before traffic"; exit 1; }
echo "== traffic (run tag ${OBS_RUN}) =="
obs_llm_traffic
obs_scrape "$A" || { echo "✗ could not scrape :15020/metrics after traffic"; exit 1; }
[ "$OBS_FAIL" -eq 0 ] && ok "all LLM requests returned the expected status"

eq() {  # eq <description> <got> <want>
  if awk -v g="$2" -v w="$3" 'BEGIN{d=g-w; exit !(d < 1e-9 && d > -1e-9)}'; then ok "$1 = $2"
  else bad "$1 = $2, expected $3"; fi
}

echo "== agentgateway_gen_ai_client_token_usage =="
U=agentgateway_gen_ai_client_token_usage_sum
eq "input tokens, obs-model, 4 requests x 42"      "$(obs_sum "$A" $U "$T" "$M" "$R" 'gen_ai_token_type="input"')" 168
eq "output tokens, 4 x 7"                         "$(obs_sum "$A" $U "$T" "$M" "$R" 'gen_ai_token_type="output"')" 28
eq "input_cache_read tokens, 4 x 10"              "$(obs_sum "$A" $U "$T" "$M" "$R" 'gen_ai_token_type="input_cache_read"')" 40
types=$(grep -F "$T" "$A" | grep "^${U}{" | grep -o 'gen_ai_token_type="[^"]*"' | sort -u | tr '\n' ' ')
echo "     token types seen: ${types}"
if obs_has "$A" $U "$T" "$M" 'gen_ai_response_model="obs-model-2026-01-01"' 'gen_ai_system="openai"'; then
  ok "gen_ai_response_model is the model the provider reported; gen_ai_system=openai"
else bad "no series with gen_ai_response_model=obs-model-2026-01-01 and gen_ai_system=openai"; fi
for l in 'gateway="agentgateway-system/agw"' 'listener="https"' "$R" 'route_rule="unknown"'; do
  obs_has "$A" $U "$T" "$l" && ok "label ${l}" || bad "no token series carries ${l}"
done

echo "== gen_ai_operation_name is always chat on 2026.7.1 =="
if obs_has "$A" $U "$T" 'gen_ai_request_model="obs-embed"' 'gen_ai_operation_name="chat"'; then
  ok "the embeddings request is labeled gen_ai_operation_name=\"chat\""
else bad "the embeddings request has no series labeled chat"; fi
eq "embeddings input tokens" "$(obs_sum "$A" $U "$T" 'gen_ai_request_model="obs-embed"' 'gen_ai_token_type="input"')" 5
if grep -F "$T" "$A" | grep -q 'gen_ai_operation_name="embeddings"'; then
  bad "a series is labeled embeddings; the cheatsheet says 2026.7.1 always reports chat"
else ok "no series is labeled embeddings"; fi

echo "== latency histograms =="
eq "request_duration count, obs-model" "$(obs_sum "$A" agentgateway_gen_ai_server_request_duration_count "$T" "$M" "$R")" 4
eq "time_to_first_token count (streamed requests only)"    "$(obs_sum "$A" agentgateway_gen_ai_server_time_to_first_token_count "$T" "$M" "$R")" 1
eq "time_per_output_token count (streamed requests only)"  "$(obs_sum "$A" agentgateway_gen_ai_server_time_per_output_token_count "$T" "$M" "$R")" 1

echo "== cost =="
eq "agentgateway_gen_ai_client_cost_usd_total, 4 x 0.000051" "$(obs_sum "$A" agentgateway_gen_ai_client_cost_usd_total "$T" "$M" "$R")" 0.000204
eq "cost_catalog_lookups status=Exact, obs-model" "$(obs_sum "$A" agentgateway_cost_catalog_lookups_total "$T" "$M" "$R" 'status="Exact"')" 4
eq "cost_catalog_lookups status=Missing, unpriced model" \
   "$(obs_sum "$A" agentgateway_cost_catalog_lookups_total "$T" "gen_ai_request_model=\"obs-unpriced-${OBS_RUN}\"" 'status="Missing"')" 1

echo "== agentgateway_guardrail_checks_total (no custom labels, so before/after) =="
for a in Reject Allow; do
  d=$(awk -v x="$(obs_sum "$A" agentgateway_guardrail_checks_total 'phase="Request"' "action=\"$a\"")" \
          -v y="$(obs_sum "$B" agentgateway_guardrail_checks_total 'phase="Request"' "action=\"$a\"")" 'BEGIN{print x-y}')
  eq "phase=Request action=${a} increase" "$d" 1
done
if grep '^agentgateway_guardrail_checks_total{' "$A" | grep -q 'team='; then
  bad "guardrail_checks carries the custom team label; the cheatsheet says it does not"
else ok "guardrail_checks has only phase and action, no custom labels"; fi

echo "== agentgateway_requests_total, protocol=llm =="
RT=agentgateway_requests_total
eq "status=500 reason=Upstream (the mock's failure)" "$(obs_sum "$A" $RT "$T" 'protocol="llm"' 'status="500"' 'reason="Upstream"')" 1
eq "status=403 reason=Guardrail"                    "$(obs_sum "$A" $RT "$T" 'protocol="llm"' 'status="403"' 'reason="Guardrail"')" 1

echo "== custom labels =="
eq "agent=\"obs-agent\" (header sent)"    "$(obs_sum "$A" $RT "$T" 'agent="obs-agent"')" 1
if obs_has "$A" $RT "$T" 'agent="unknown"'; then ok "agent=\"unknown\" when the header is absent"
else bad "no series with agent=\"unknown\""; fi

echo "== model label is not capped on patch.2 =="
if obs_has "$A" $U "$T" "gen_ai_request_model=\"obs-unpriced-${OBS_RUN}\""; then
  ok "a model name unique to this run became its own label value"
else bad "the run-unique model name is not a label value (capped? check the agentgateway version)"; fi

obs_finish llm-metrics
