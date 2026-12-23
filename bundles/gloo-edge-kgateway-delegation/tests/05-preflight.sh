#!/usr/bin/env bash
# Gateway programmed, every parent and child route accepted, both RouteTables and VirtualServices too.
set -euo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"; . "$here/helpers/lib.sh"
sel="solomog.io/bundle=gloo-edge-kgateway-delegation,!dlg/test"  # not the other tests' scratch routes
k -n dlg-client rollout status deploy/client --timeout=60s >/dev/null
k -n dlg-shared rollout status deploy/backend --timeout=60s >/dev/null
k -n dlg-gw wait gateway.gateway.networking.k8s.io/dlg --for=condition=Programmed --timeout=60s >/dev/null
bad="$(k get httproutes.gateway.networking.k8s.io -A -l "$sel" -o json | jq -r '.items[]
  | "\(.metadata.namespace)/\(.metadata.name) parents=\(.status.parents|length) ok=\([.status.parents[]?.conditions[]|.status=="True"]|length>0 and all)"')"
echo "$bad" | sed 's/^/  HTTPRoute /'
edge="$(k get virtualservices.gateway.solo.io,routetables.gateway.solo.io -A -l "$sel" -o json | jq -r '.items[]
  | "\(.kind) \(.metadata.namespace)/\(.metadata.name) \(.status.statuses["gloo-system"].state)"')"
echo "$edge" | sed 's/^/  /'
if echo "$bad" | grep -q 'ok=false' || echo "$edge" | grep -qv 'Accepted$'; then echo "  ✗ a route isn't accepted"; exit 1; fi
echo "  ✓ every route accepted on both gateways"
