#!/usr/bin/env bash
# The v0.x admission webhook is gone, and a v1 HTTPRoute write succeeds (server dry run). While
# that webhook remains, every Gateway, GatewayClass, and HTTPRoute write goes through its
# admission server, and fails whenever that server is down.
set -euo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
. "$here/helpers/lib.sh"
fail=0
if k get validatingwebhookconfiguration gateway-api-admission >/dev/null 2>&1; then
  echo "  ✗ webhook gateway-api-admission still present"; fail=1
else echo "  webhook gateway-api-admission: gone"; fi
ns="$(k get ns gateway-system -o jsonpath='{.status.phase}' 2>/dev/null || true)"
echo "  namespace gateway-system: ${ns:-gone}"
[ -z "$ns" ] || [ "$ns" = Terminating ] || fail=1
out="$(k apply --dry-run=server -f - 2>&1 <<YAML
apiVersion: $GROUP/v1
kind: HTTPRoute
metadata: {name: probe, namespace: gwup-a}
spec:
  parentRefs: [{name: gwup}]
  hostnames: [probe.gwup.test]
  rules: [{backendRefs: [{name: app, port: 80}]}]
YAML
)" || true
echo "  v1 HTTPRoute dry run: $out"
case "$out" in *created*) ;; *) fail=1 ;; esac
[ "$fail" = 0 ] && echo "  ✓ no legacy webhook; v1 writes accepted"
exit "$fail"
