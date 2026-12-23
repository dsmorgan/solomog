#!/usr/bin/env bash
# The same requests get the same answer from the VirtualService/RouteTable tree and the HTTPRoute
# tree: status, which child matched, and the timeout that applied. Parent timeout 7s: tenant A
# inherits it, tenant B's child overrides it with 3s, inf-global keeps the 15s default.
set -euo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"; . "$here/helpers/lib.sh"
fail=0
for t in a b; do
  [ "$t" = a ] && ms=7000 || ms=3000
  want="/anything/app/v1 200 tenant-$t $ms
/anything/app/other 404 - -
/anything/shared/info 200 inf-global 15000
/anything/shared/other 404 - -
/outside 404 - -"
  for gw in edge kgw; do
    got="$(probe "$gw" "tenant-$t" /anything/app/v1 /anything/app/other /anything/shared/info /anything/shared/other /outside)"
    if [ "$got" = "$want" ]; then echo "  ✓ $gw tenant-$t: 5/5 as expected"; else
      echo "  ✗ $gw tenant-$t (< want, > got):"; diff <(echo "$want") <(echo "$got") | sed 's/^/      /' || true; fail=1; fi
  done
done
exit "$fail"
