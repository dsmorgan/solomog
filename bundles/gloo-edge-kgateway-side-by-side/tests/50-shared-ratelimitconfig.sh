#!/usr/bin/env bash
# ratelimitconfigs.ratelimit.solo.io is the one CRD both products serve. On a kgateway
# RateLimitConfig (namespace sbs-gw), this test shows:
#   - Gloo Edge's validation webhook (gloo.gloo-system.svc) checks it, and refuses one it can't
#     parse even with Settings validation.alwaysAccept=true. The error names Gloo Edge.
#   - A valid one is ACCEPTED.
# Right after a Helm sync of Gloo Edge (a bundle apply), its webhook fails open for about a minute:
# gateway-certgen issues a new certificate and gloo serves the old one until the mounted Secret
# refreshes, so the API server can't verify it and failurePolicy Ignore admits the request
# unvalidated. The test retries for up to 3 minutes and reports how long that lasted.
# Not asserted here (see docs/details.md): both controllers write that same status shape on every
# RateLimitConfig, their own and the other's, under the same manager name (`executable`).
set -euo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
. "$here/helpers/lib.sh"
fail=0
rlc() {  # <name> <unit>
  cat <<YAML
apiVersion: ratelimit.solo.io/v1alpha1
kind: RateLimitConfig
metadata: {name: $1, namespace: sbs-gw, labels: {solomog.io/bundle: gloo-edge-kgateway-side-by-side}}
spec:
  raw:
    descriptors: [{key: generic_key, value: $1, rateLimit: {requestsPerUnit: 5, unit: $2}}]
    rateLimits: [{actions: [{genericKey: {descriptorValue: $1}}]}]
YAML
}
trap 'k -n sbs-gw delete ratelimitconfig sbs-shared sbs-shared-bad --ignore-not-found >/dev/null 2>&1 || true' EXIT

start="$(date +%s)"; denied=0
while :; do
  out="$(rlc sbs-shared-bad FORTNIGHT | k apply -f - 2>&1 || true)"
  case "$out" in *'admission webhook "gloo.gloo-system.svc" denied'*) denied=1; break ;; esac
  k -n sbs-gw delete ratelimitconfig sbs-shared-bad --ignore-not-found >/dev/null 2>&1 || true
  [ $(( $(date +%s) - start )) -ge 180 ] && break
  sleep 10
done
waited=$(( $(date +%s) - start ))
echo "  invalid unit in sbs-gw: $(printf '%s' "$out" | head -n 1 | cut -c1-150)"
if [ "$denied" = 1 ]; then
  [ "$waited" -gt 0 ] && echo "  (admitted unvalidated for ${waited}s first: Gloo Edge's webhook was failing open after a sync)"
else
  echo "    ✗ want a denial from Gloo Edge's webhook within 180s"; fail=1
fi

rlc sbs-shared MINUTE | k apply -f - >/dev/null
st=""
for i in $(seq 1 20); do
  st="$(k -n sbs-gw get ratelimitconfig sbs-shared -o jsonpath='{.status.state}' 2>/dev/null || true)"
  [ "$st" = ACCEPTED ] && break; sleep 1
done
echo "  valid RateLimitConfig in sbs-gw: ${st:-no status}"
[ "$st" = ACCEPTED ] || fail=1
[ "$fail" = 0 ] && echo "  ✓ Gloo Edge validates kgateway's RateLimitConfigs; valid ones are accepted"
exit "$fail"
