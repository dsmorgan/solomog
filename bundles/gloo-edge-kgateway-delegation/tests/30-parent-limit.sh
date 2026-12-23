#!/usr/bin/env bash
# One shared child under more than 32 parents. kgateway writes one status.parents entry on the
# child per parent route, and Gateway API caps that list at 32. Past it:
#   - traffic works for every tenant, but every status update of the child is refused
#   - so a child that breaks later still says ResolvedRefs=True
# The fix is a layer of middle routes, each with at most 32 parents: status is complete again.
set -euo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"; . "$here/helpers/lib.sh"
N=40; sel=dlg/test=t30
cleanup() { k delete httproutes.gateway.networking.k8s.io -A -l "$sel" --wait=false >/dev/null 2>&1 || true; }
trap cleanup EXIT
child() {  # <name> <backendRef>
  cat <<YAML
---
apiVersion: gateway.networking.k8s.io/v1
kind: HTTPRoute
metadata: {name: $1, namespace: dlg-shared, labels: {$BUNDLE_LABEL, dlg/test: t30, delegation.kgateway.dev/label: $1}}
spec:
  rules:
    - matches: [{path: {type: PathPrefix, value: /anything/t30}}]
      backendRefs: [$2]
YAML
}
to() { echo "{group: delegation.kgateway.dev, kind: label, name: $1, namespace: all}"; }
{
  child t30-flat "{name: backend, port: 80}"
  child t30-leaf "{name: backend, port: 80}"
  child t30-mid1 "$(to t30-leaf)"
  child t30-mid2 "$(to t30-leaf)"
  for i in $(seq 1 $N); do for shape in flat tree; do
    [ "$shape" = flat ] && ref=t30-flat || ref=t30-mid$(( (i - 1) / 20 + 1 ))
    cat <<YAML
---
apiVersion: gateway.networking.k8s.io/v1
kind: HTTPRoute
metadata: {name: t30-$shape$i, namespace: dlg-gw, labels: {$BUNDLE_LABEL, dlg/test: t30}}
spec:
  parentRefs: [{name: dlg}]
  hostnames: [t30-$shape$i.dlg.test]
  rules:
    - matches: [{path: {type: PathPrefix, value: /anything/t30}}]
      backendRefs: [$(to $ref)]
YAML
  done; done
} | k create -f - >/dev/null
parents() { k -n dlg-shared get httproutes.gateway.networking.k8s.io "$1" -o json | jq '.status.parents|length'; }
all_ok() {  # <shape> → how many of the N hosts answer 200
  k -n dlg-client exec deploy/client -- sh -c 'for i in $(seq 1 '$N'); do curl -s -o /dev/null -m 5 -w "%{http_code}\n" -H "Host: t30-'"$1"'$i.dlg.test" http://dlg.dlg-gw.svc:8080/anything/t30; done' | grep -c 200 || true
}
fail=0
wait_for 45 $N all_ok flat || fail=1
wait_for 45 $N all_ok tree || fail=1
wait_for 30 20 parents t30-mid1 || fail=1; wait_for 30 20 parents t30-mid2 || fail=1; wait_for 30 2 parents t30-leaf || fail=1
echo "  flat: $N/$N hosts 200, child status lists $(parents t30-flat) of $N parents"
echo "  tree: $N/$N hosts 200, parents listed mid1 $(parents t30-mid1), mid2 $(parents t30-mid2), leaf $(parents t30-leaf)"

# Break both shared children the same way and compare what their status says.
for c in t30-flat t30-leaf; do
  k -n dlg-shared patch httproutes.gateway.networking.k8s.io "$c" --type json \
    -p '[{"op":"replace","path":"/spec/rules/0/backendRefs/0/name","value":"gone"}]' >/dev/null
done
wait_for 30 500 code kgw t30-flat1 /anything/t30 || fail=1
wait_for 30 500 code kgw t30-tree1 /anything/t30 || fail=1
resolved() { k -n dlg-shared get httproutes.gateway.networking.k8s.io "$1" -o json | jq -r '[.status.parents[].conditions[]|select(.type=="ResolvedRefs")|.status]|unique|join(",")'; }
wait_for 30 False resolved t30-leaf || fail=1
sleep 5
flat="$(resolved t30-flat)"
echo "  after breaking the backend, both answer 500. ResolvedRefs: flat=$flat (stale), tree leaf=$(resolved t30-leaf)"
[ "$flat" = True ] || { echo "    flat status is no longer stale: has kgateway changed how it reports child parents?"; fail=1; }
[ "$fail" = 0 ] && echo "  ✓ over 32 parents the child's status freezes and hides failures; a middle layer fixes it"
exit "$fail"
