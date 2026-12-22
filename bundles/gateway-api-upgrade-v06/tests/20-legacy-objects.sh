#!/usr/bin/env bash
# The objects written at v1beta1 and v1alpha2 before the upgrade read back at v1 unchanged:
# hostnames, cross-namespace parent, and the ReferenceGrant's from/to (v0.6 and later).
set -euo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
. "$here/helpers/lib.sh"
fail=0
for r in gwup-a/tenant-1 gwup-b/tenant-2 gwup-b/tenant-3; do
  got="$(k -n "${r%/*}" get "httproutes.v1.$GROUP" "${r#*/}" -o jsonpath='{.apiVersion} {.spec.hostnames[0]} {.spec.parentRefs[0].name}' 2>&1 || true)"
  echo "  $r: $got"
  [ "$got" = "$GROUP/v1 ${r#*/}.gwup.test gwup" ] || fail=1
done
if [ -n "$(k -n gwup-a get "referencegrants.$GROUP" -l solomog.io/bundle=gateway-api-upgrade-v06 -o name 2>/dev/null)" ]; then
  g="$(k -n gwup-a get "referencegrants.v1.$GROUP" from-gwup-b -o jsonpath='{.apiVersion} {.spec.from[0].namespace} {.spec.to[0].kind}' 2>&1 || true)"
  echo "  gwup-a/from-gwup-b: $g"
  [ "$g" = "$GROUP/v1 gwup-b Service" ] || fail=1
else
  echo "  no ReferenceGrant: the legacy version had none in its standard channel (v0.5.x)"
fi
[ "$fail" = 0 ] && echo "  ✓ legacy objects intact at v1"
exit "$fail"
