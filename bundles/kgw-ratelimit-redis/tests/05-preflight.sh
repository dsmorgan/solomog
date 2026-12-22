#!/usr/bin/env bash
# The control: kgateway version, the class and Gateway accepted, the policy attached, the
# RateLimitConfig accepted, Redis ready, and the class's rate limiter ready and on TLS Redis.
# A failure here is an environment problem, not a product finding.
set -euo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
. "$here/helpers/lib.sh"
fail=0

chart="$(helm --kube-context "$CONTEXT" -n "$EXT_NS" list -o json | jq -r '.[] | select(.name=="kgateway") | .chart')"
echo "  kgateway: ${chart:-<not found>}"

cls="$(k get gatewayclass "$CLASS" -o jsonpath='{.status.conditions[?(@.type=="Accepted")].status}')"
gw="$(k -n "$APP_NS" get gateway kgwrl -o jsonpath='{.status.conditions[?(@.type=="Programmed")].status}')"
echo "  GatewayClass $CLASS Accepted=$cls, Gateway kgwrl Programmed=$gw"
[ "$cls" = True ] && [ "$gw" = True ] || fail=1

p="$(k -n "$APP_NS" get enterprisekgatewaytrafficpolicy kgwrl -o jsonpath='{.status.ancestors[0].conditions[?(@.type=="Attached")].status}')"
rl="$(k -n "$APP_NS" get ratelimitconfig kgwrl -o jsonpath='{.status.state}')"
echo "  EnterpriseKgatewayTrafficPolicy kgwrl Attached=${p:-<none>}, RateLimitConfig kgwrl: ${rl:-<none>}"
[ "$p" = True ] && [ "$rl" = ACCEPTED ] || fail=1

redis_ready="$(k -n "$APP_NS" get deploy kgwrl-redis -o jsonpath='{.status.readyReplicas}' 2>/dev/null || true)"
pong="$(redis ping 2>/dev/null || true)"
ver="$(redis info server 2>/dev/null | tr -d '\r' | sed -n 's/^redis_version://p' || true)"
echo "  Redis ready: ${redis_ready:-0}, ping over TLS: ${pong:-<none>}, version: ${ver:-?}"
[ "$pong" = PONG ] || fail=1

ready="$(k -n "$EXT_NS" get deploy "$RL_DEPLOY" -o jsonpath='{.status.readyReplicas}' 2>/dev/null || true)"
echo "  $RL_DEPLOY ready: ${ready:-0}"
if [ "${ready:-0}" -ge 1 ]; then
  tls="$(k -n "$EXT_NS" logs "deploy/$RL_DEPLOY" 2>/dev/null | grep -c 'Using TLS for Redis connection' || true)"
  echo "  $RL_DEPLOY log 'Using TLS for Redis connection': ${tls:-0}"
  [ "${tls:-0}" -ge 1 ] || fail=1
else
  fail=1
  echo "  no rate limiter: check the kgateway controller log for 'failed to get helm values'."
  echo "  A Secret named with a namespace other than $EXT_NS is refused there and nowhere else."
fi

[ "$fail" = 0 ] && echo "  ✓ environment ready" || echo "  ✗ re-run apply; for kgateway itself: solomog kgateway CLUSTER=$CLUSTER KGATEWAY_HA=true"
exit "$fail"
