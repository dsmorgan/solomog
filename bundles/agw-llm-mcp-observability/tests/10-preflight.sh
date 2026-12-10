#!/usr/bin/env bash
# The control. Everything here is environment, not documented behavior: if this fails, a failure
# in a later test says nothing about the cheatsheets.
set -uo pipefail
. "$(dirname "$0")/../helpers/lib-obs.sh"
obs_require_env

echo "== agentgateway version =="
ver=$(obs_k get deploy -n "$OBS_NS" "$GATEWAY" -o jsonpath='{.spec.template.spec.containers[0].image}' 2>/dev/null | sed 's/.*://')
case "$ver" in
  2026.7.1-patch.2) ok "agentgateway ${ver}, the release the cheatsheets were checked against" ;;
  2026.7.1*)        echo "   ! agentgateway ${ver}: same LTS line, but the cheatsheets were checked on patch.2."
                    echo "     patch.7+ caps the model and MCP resource labels, so tests 20 and 40 may differ." ;;
  "")               bad "no ${GATEWAY} deployment in ${OBS_NS}" ;;
  *)                echo "   ! agentgateway ${ver} is NOT 2026.7.1. Expect differences; see docs/details.md." ;;
esac

echo "== workloads =="
# Wait rather than sample once: mcp-server downloads from npm at start.
for d in obs-lab/mock-llm obs-lab/mcp-server obs-lab/obs-otel-collector "${OBS_NS}/${GATEWAY}"; do
  ns=${d%%/*}; name=${d##*/}
  if obs_k rollout status deploy/"$name" -n "$ns" --timeout=180s >/dev/null 2>&1; then
    ok "${d} ready"
  else
    bad "${d} not ready within 180s (logs: kubectl --context ${CONTEXT} logs -n ${ns} deploy/${name})"
  fi
done

echo "== policies accepted and attached =="
for p in obs-llm-routes obs-llm-guard obs-mcp-jwt obs-telemetry; do
  st=$(obs_k get enterpriseagentgatewaypolicy -n "$OBS_NS" "$p" \
        -o jsonpath='{range .status.ancestors[*]}{range .conditions[*]}{.type}={.status} {end}{end}' 2>/dev/null)
  case "$st" in
    *"Accepted=True"*"Attached=True"*) ok "${p}" ;;
    "") bad "${p}: no status (was the bundle applied to this cluster?)" ;;
    *)  bad "${p}: ${st}" ;;
  esac
done

echo "== gateway parameters (cost catalog) =="
ref=$(obs_k get gateway "$GATEWAY" -n "$OBS_NS" -o jsonpath='{.spec.infrastructure.parametersRef.name}' 2>/dev/null)
if [ "$ref" = obs-params ]; then ok "Gateway ${GATEWAY} references obs-params"
else bad "Gateway ${GATEWAY} parametersRef is '${ref}', expected obs-params (re-apply the bundle)"; fi

echo "== one-request smoke test per protocol =="
c=$(obs_llm obs-llm /v1/chat/completions "$(obs_chat_body obs-model smoke)")
if [ "$c" = 200 ] && grep -q 'obs-canary' "$OBS_BODY"; then ok "LLM route answers through the mock"
else bad "LLM route: HTTP ${c} $(head -c 200 "$OBS_BODY")"; fi
sid=""
for i in 1 2 3 4 5 6; do sid=$(obs_mcp_init /obs-mcp 2>/dev/null); [ -n "$sid" ] && break; sleep 5; done
if [ -n "$sid" ]; then ok "MCP route completes initialize"; else bad "MCP initialize failed after 6 attempts"; fi

obs_finish preflight
