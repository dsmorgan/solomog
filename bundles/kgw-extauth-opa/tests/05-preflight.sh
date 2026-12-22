#!/usr/bin/env bash
# The control: kgateway version, the GatewayClass and Gateway accepted, both policies attached,
# the rate-limit config accepted, and the class's extensions running. A failure here is an
# environment problem, not a product finding.
set -euo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
. "$here/helpers/lib.sh"
fail=0

chart="$(helm --kube-context "$CONTEXT" -n "$EXT_NS" list -o json | jq -r '.[] | select(.name=="kgateway") | .chart')"
echo "  kgateway: ${chart:-<not found>}"

cls="$(k get gatewayclass "$CLASS" -o jsonpath='{.status.conditions[?(@.type=="Accepted")].status}')"
gw="$(k -n "$APP_NS" get gateway kgwopa -o jsonpath='{.status.conditions[?(@.type=="Programmed")].status}')"
echo "  GatewayClass $CLASS Accepted=$cls, Gateway kgwopa Programmed=$gw"
[ "$cls" = True ] && [ "$gw" = True ] || fail=1

for p in kgwopa-extauth kgwopa-limited; do
  r="$(k -n "$APP_NS" get enterprisekgatewaytrafficpolicy "$p" -o jsonpath='{.status.ancestors[0].conditions[?(@.type=="Attached")].status}')"
  echo "  EnterpriseKgatewayTrafficPolicy $p Attached=${r:-<none>}"
  [ "$r" = True ] || fail=1
done
rl="$(k -n "$APP_NS" get ratelimitconfig kgwopa-limited -o jsonpath='{.status.state}')"
echo "  RateLimitConfig kgwopa-limited: ${rl:-<none>}"
[ "$rl" = ACCEPTED ] || fail=1

for d in ext-auth-service rate-limiter; do
  ready="$(k -n "$EXT_NS" get deploy "$d-$CLASS" -o jsonpath='{.status.readyReplicas}' 2>/dev/null || true)"
  echo "  $d-$CLASS ready: ${ready:-0}"
  [ "${ready:-0}" -ge 1 ] || fail=1
done

n="$(proxy_pods | wc -l | tr -d ' ')"
echo "  proxy pods: $n"
[ "$n" -ge 1 ] || fail=1

[ "$fail" = 0 ] && echo "  ✓ environment ready" || echo "  ✗ re-run apply; for kgateway itself: solomog kgateway CLUSTER=$CLUSTER KGATEWAY_HA=true"
exit "$fail"
