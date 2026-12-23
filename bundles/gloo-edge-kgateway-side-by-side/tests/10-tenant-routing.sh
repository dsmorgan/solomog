#!/usr/bin/env bash
# Each tenant answers on the gateway that serves it and gets 404 on the other one:
#   tenant-a  not moved  → Gloo Edge only
#   tenant-b  moved      → kgateway only
#   tenant-c  mid-move   → both, until the load balancer or DNS flips
set -euo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
. "$here/helpers/lib.sh"
fail=0; saw503=0
check() {  # <gateway> <tenant> <want code> <want marker>
  local got; got="$(call "$1" "$2")"
  printf '  %-4s %-8s → %s\n' "$1" "$2" "$got"
  case "$got" in "$3 $4 "*) ;; *) fail=1 ;; esac
  case "$got" in 503*) saw503=1 ;; esac
}
check edge tenant-a 200 gloo-edge
check edge tenant-b 404 -
check edge tenant-c 200 gloo-edge
check kgw  tenant-a 404 -
check kgw  tenant-b 200 kgateway
check kgw  tenant-c 200 kgateway
if [ "$fail" = 0 ]; then echo "  ✓ each tenant is served only where its routes are"; else
  echo "  ✗ a tenant answered where it shouldn't, or not where it should."
  [ "$saw503" = 1 ] && echo "    503 means plaintext into STRICT mTLS. On edge: Gloo Edge auto mTLS is off (Settings" \
    "istioOptions.enableIntegration must be true). On kgw: the proxy has no istio-proxy/sds."
fi
exit "$fail"
