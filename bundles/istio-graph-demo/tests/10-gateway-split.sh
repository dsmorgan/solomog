#!/usr/bin/env bash
# Gateway → VirtualService → DestinationRule subsets: both catalog versions answer, v1 more often.
set -euo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"; . "$here/helpers/lib.sh"
out="$(k -n istiodemo-partner exec deploy/client -- sh -c 'for i in $(seq 60); do curl -s -m 5 -H "Host: shop.istiodemo.test" http://ingress.istiodemo-gw/catalog/hostname; done')"
v1="$(printf '%s\n' "$out" | grep -c catalog-v1 || true)"; v2="$(printf '%s\n' "$out" | grep -c catalog-v2 || true)"
check "60 requests, all answered by catalog" "$((v1 + v2))" 60
check "80/20 split favors v1 and reaches v2 (v1=$v1 v2=$v2)" "$([ "$v1" -gt "$v2" ] && [ "$v2" -gt 0 ] && echo yes)" yes
check "the default route reaches web" "$(from partner -H 'Host: shop.istiodemo.test' http://ingress.istiodemo-gw/hostname | grep -c 'web-')" 1
