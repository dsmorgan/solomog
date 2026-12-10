#!/usr/bin/env bash
# Attach obs-params to the Gateway. A Gateway has ONE infrastructure.parametersRef, so this
# bundle owns it -- it is not clash-safe with another bundle that sets its own (for example
# agw-policy-logging). The proxy rolls when the reference changes; wait for that, so the tests
# do not race a half-rolled deployment.
set -euo pipefail

NS=agentgateway-system
PARAMS=obs-params
K="kubectl --context $CONTEXT"

current=$($K get gateway "$GATEWAY" -n "$NS" -o jsonpath='{.spec.infrastructure.parametersRef.name}' 2>/dev/null || true)
if [ -n "$current" ] && [ "$current" != "$PARAMS" ]; then
  echo "    NOTE: Gateway/$GATEWAY referenced EnterpriseAgentgatewayParameters/$current; replacing it with $PARAMS"
fi

$K patch gateway "$GATEWAY" -n "$NS" --type=merge \
  -p "{\"spec\":{\"infrastructure\":{\"parametersRef\":{\"group\":\"enterpriseagentgateway.solo.io\",\"kind\":\"EnterpriseAgentgatewayParameters\",\"name\":\"$PARAMS\"}}}}" \
  >/dev/null
echo "    attached EnterpriseAgentgatewayParameters/$PARAMS to Gateway/$GATEWAY"

# Give the controller a moment to update the deployment, then wait for the roll.
sleep 5
$K rollout status deploy/"$GATEWAY" -n "$NS" --timeout=180s
