#!/usr/bin/env bash
# sessionPersistence alone can't slide. Permanent + absoluteTimeout 6s: an active client (a request
# every 2 s) gets one Set-Cookie, no renewal, and loses the session at 6 s. idleTimeout isn't a
# field of Gateway API 1.6 HTTPRoutes at all.
set -euo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"; . "$here/helpers/lib.sh"
got="$(client 'j="$(mktemp)"; out=""; for t in 0 2 4 6 8; do [ $t = 0 ] || sleep 2; set -- $(req persist-permanent -b "$j" -c "$j"); [ "$3" = - ] || out="$out$t "; done; echo "$out"')"
echo "  Set-Cookie at (seconds): $got"
case "$got" in "0 6 "|"0 8 ") echo "  ✓ no renewal while active; a new session at the absolute timeout" ;; *) echo "  ✗ want 0 and then 6 or 8"; exit 1 ;; esac
err="$(k apply --dry-run=server -f - 2>&1 <<'Y' || true
apiVersion: gateway.networking.k8s.io/v1
kind: HTTPRoute
metadata: {name: t20-idle, namespace: sls}
spec: {parentRefs: [{name: sls}], rules: [{backendRefs: [{name: app-persist, port: 80}], sessionPersistence: {type: Cookie, sessionName: x, idleTimeout: 6s}}]}
Y
)"
echo "$err" | grep -q 'unknown field.*idleTimeout' && echo "  ✓ idleTimeout is rejected: unknown field" || { echo "  ✗ idleTimeout: $err"; exit 1; }
