#!/usr/bin/env bash
# Neither controller writes to the other's objects, and nothing rewrites them in a loop.
#   Gloo Edge's field manager is `gloo`. kgateway's are `solo.io/enterprise-kgateway` and, for
#   status, `gloo-gateway` (its own name; it shows on clusters with no Gloo Edge too).
#   istiod (`pilot-discovery`) claims an empty status on every HTTPRoute; it writes no parents.
set -euo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
. "$here/helpers/lib.sh"
fail=0
KGW_MGR='solo.io/enterprise-kgateway|gloo-gateway/'

for v in "virtualservices.gateway.solo.io sbs-edge tenant-a" "virtualservices.gateway.solo.io sbs-edge tenant-c" \
         "upstreams.gloo.solo.io sbs-edge backend" "deploy gloo-system gateway-proxy"; do
  set -- $v; m="$(managers "$1" "$2" "$3")"
  echo "  Gloo Edge $1 $2/$3: $m"
  if printf '%s' "$m" | grep -Eq "$KGW_MGR"; then echo "    ✗ kgateway wrote to it"; fail=1; fi
done
for v in "gateway.gateway.networking.k8s.io sbs-gw sbs" "httproute sbs-gw tenant-b" "httproute sbs-gw tenant-c" \
         "deploy sbs-gw sbs" "referencegrant sbs-backend from-sbs-gw"; do
  set -- $v; m="$(managers "$1" "$2" "$3")"
  echo "  kgateway $1 $2/$3: $m"
  if printf '%s' "$m" | grep -Eq '(^|,)gloo/'; then echo "    ✗ Gloo Edge wrote to it"; fail=1; fi
done
for r in tenant-b tenant-c; do
  c="$(k -n sbs-gw get httproute "$r" -o json | jq -r '[.status.parents[]?.controllerName] | unique | join(",")')"
  echo "  HTTPRoute $r status parents from: $c"
  [ "$c" = solo.io/enterprise-kgateway ] || fail=1
done

rv() {
  for v in "virtualservices.gateway.solo.io sbs-edge tenant-a" "virtualservices.gateway.solo.io sbs-edge tenant-c" \
           "upstreams.gloo.solo.io sbs-edge backend" "gateway.gateway.networking.k8s.io sbs-gw sbs" \
           "httproute sbs-gw tenant-b" "httproute sbs-gw tenant-c"; do
    set -- $v; printf '%s/%s=%s ' "$2" "$3" "$(k -n "$2" get "$1" "$3" -o jsonpath='{.metadata.resourceVersion}')"
  done
}
before="$(rv)"; sleep 20; after="$(rv)"
if [ "$before" = "$after" ]; then echo "  resourceVersions unchanged over 20s (no write loop)"; else
  echo "  ✗ objects rewritten within 20s:"; echo "    before $before"; echo "    after  $after"; fail=1
fi
[ "$fail" = 0 ] && echo "  ✓ each controller writes only its own objects"
exit "$fail"
