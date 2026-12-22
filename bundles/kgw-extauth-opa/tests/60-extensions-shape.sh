#!/usr/bin/env bash
# The GatewayClass's parameters shape its shared extensions: extauth and the rate limiter run
# 2 replicas each, with CPU requests and PodDisruptionBudgets, and the proxy runs under an HPA
# with its own PDB. An extauth pod with no CPU request gets the lowest CPU weight on a busy node,
# which is how extauth starts missing the 200 ms timeout (tests/30) in production.
set -euo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
. "$here/helpers/lib.sh"
fail=0

for d in ext-auth-service rate-limiter; do
  j="$(k -n "$EXT_NS" get deploy "$d-$CLASS" -o json)"
  reps="$(echo "$j" | jq -r '.spec.replicas')"
  cpu="$(echo "$j" | jq -r '[.spec.template.spec.containers[].resources.requests.cpu // empty] | join(",")')"
  pdb="$(k -n "$EXT_NS" get pdb "$d-$CLASS" -o jsonpath='{.spec.minAvailable}' 2>/dev/null || true)"
  echo "  $d-$CLASS: replicas=$reps cpu request=${cpu:-<none>} pdb minAvailable=${pdb:-<none>}"
  [ "$reps" = 2 ] && [ -n "$cpu" ] && [ "$pdb" = 1 ] || fail=1
done

hpa="$(k -n "$APP_NS" get hpa kgwopa -o jsonpath='{.spec.minReplicas}-{.spec.maxReplicas} current={.status.currentReplicas}' 2>/dev/null || true)"
pdb="$(k -n "$APP_NS" get pdb kgwopa -o jsonpath='{.spec.minAvailable}' 2>/dev/null || true)"
echo "  proxy: hpa ${hpa:-<none>}, pdb minAvailable=${pdb:-<none>}"
case "$hpa" in 2-4*) ;; *) fail=1 ;; esac
[ "$pdb" = 1 ] || fail=1

if [ "$fail" = 0 ]; then
  echo "  ✓ extensions and proxy are in the production shape"
else
  echo "  ✗ the extension settings come only from the GatewayClass's parametersRef"
  echo "    (kgwopa-extensions); sharedExtensions on a Gateway's own parameters are ignored."
fi
exit "$fail"
