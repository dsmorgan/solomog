#!/usr/bin/env bash
# Both gateways reach the one STRICT-mTLS backend with their own mesh identity, and a caller
# outside the mesh can't reach it at all. The identity comes from the X-Forwarded-Client-Cert
# header the backend's sidecar adds: it only exists when the gateway presented a mesh cert.
set -euo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
. "$here/helpers/lib.sh"
fail=0
edge="$(call edge tenant-a | awk '{print $3}')"
kgw="$(call kgw tenant-b | awk '{print $3}')"
echo "  Gloo Edge caller: $edge"
echo "  kgateway caller:  $kgw"
case "$edge" in spiffe://*/ns/gloo-system/sa/gateway-proxy) ;; *) fail=1 ;; esac
case "$kgw" in spiffe://*/ns/sbs-gw/sa/sbs) ;; *) fail=1 ;; esac

direct="$(k -n sbs-client exec deploy/client -- curl -s -o /dev/null -m 5 -w '%{http_code}' \
            http://backend.sbs-backend.svc/headers 2>/dev/null || true)"
echo "  client outside the mesh, straight to the backend: ${direct:-000} (want 000: STRICT refuses plaintext)"
[ "${direct:-000}" = 000 ] || fail=1

if [ "$fail" = 0 ]; then echo "  ✓ two gateways, two mesh identities, one STRICT backend"; else
  echo "  ✗ an empty identity means that gateway sent plaintext; a 200 straight to the backend means"
  echo "    PeerAuthentication/strict in sbs-backend isn't in force."
fi
exit "$fail"
