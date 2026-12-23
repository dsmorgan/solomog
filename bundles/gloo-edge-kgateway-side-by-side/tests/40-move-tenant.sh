#!/usr/bin/env bash
# Move a scratch tenant (tenant-d) from Gloo Edge to kgateway and back with helpers/move-tenant.sh,
# checking both gateways at every step, then remove it. Leaves tenant-a, -b and -c alone.
set -euo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
. "$here/helpers/lib.sh"
t=tenant-d
cleanup() {
  k -n sbs-edge delete virtualservices.gateway.solo.io "$t" --ignore-not-found >/dev/null 2>&1 || true
  k -n sbs-gw delete httproute "$t" --ignore-not-found >/dev/null 2>&1 || true
}
trap cleanup EXIT
cleanup
fail=0
expect() {  # <step> <want edge code> <want kgw code>
  local e g; e="$(call edge "$t" | awk '{print $1}')"; g="$(call kgw "$t" | awk '{print $1}')"
  echo "  after $1: edge $e, kgw $g (want $2, $3)"
  [ "$e" = "$2" ] && [ "$g" = "$3" ] || fail=1
}
echo "  start on Gloo Edge:"; bash "$here/helpers/move-tenant.sh" "$t" to-edge
expect "start" 200 404
echo "  move to kgateway:"; bash "$here/helpers/move-tenant.sh" "$t" to-kgateway
expect "to-kgateway" 404 200
echo "  move back to Gloo Edge:"; bash "$here/helpers/move-tenant.sh" "$t" to-edge
expect "to-edge" 200 404
[ "$fail" = 0 ] && echo "  ✓ a tenant moves by host in both directions, served throughout by one gateway or both"
exit "$fail"
