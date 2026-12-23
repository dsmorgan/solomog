#!/usr/bin/env bash
# Move one tenant between the gateways, by host, in the order a zero-downtime cutover needs:
#   to-kgateway: 1. add the HTTPRoute on kgateway (both gateways serve the host)
#                2. point the load balancer or DNS for the host at kgateway (not done here)
#                3. delete the tenant's VirtualService on Gloo Edge
#   to-edge:     the same, the other way round (VirtualService first, then delete the HTTPRoute)
#   both:        step 1 only, so both gateways serve the host
#
#   CONTEXT=vcluster-docker_<cluster> bash helpers/move-tenant.sh <tenant> <to-kgateway|to-edge|both>
#
# A tenant is a host, <tenant>.sbs.test, routed to the shared backend. Objects carry the label
# sbs.solomog.io/tenant=<tenant>. Re-applying the bundle restores tenant-a, -b and -c, but doesn't
# delete what this script created for them.
set -euo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
. "$here/helpers/lib.sh"
t="${1:?tenant, for example tenant-a}"; to="${2:?to-kgateway, to-edge or both}"

add_route() {
  k apply -f - <<YAML
apiVersion: gateway.networking.k8s.io/v1
kind: HTTPRoute
metadata:
  name: $t
  namespace: sbs-gw
  labels: {$LABEL_KV, sbs.solomog.io/tenant: $t}
spec:
  parentRefs: [{name: sbs}]
  hostnames: [$t.sbs.test]
  rules:
    - filters:
        - type: RequestHeaderModifier
          requestHeaderModifier: {add: [{name: X-Sbs-Gateway, value: kgateway}]}
      backendRefs: [{name: backend, namespace: sbs-backend, port: 80}]
YAML
  k -n sbs-gw wait httproute "$t" --for=jsonpath='{.status.parents[0].conditions[?(@.type=="Accepted")].status}'=True --timeout=60s >/dev/null
}
add_vs() {
  k apply -f - <<YAML
apiVersion: gateway.solo.io/v1
kind: VirtualService
metadata:
  name: $t
  namespace: sbs-edge
  labels: {$LABEL_KV, sbs.solomog.io/tenant: $t}
spec:
  virtualHost:
    domains: [$t.sbs.test]
    options:
      headerManipulation:
        requestHeadersToAdd:
          - header: {key: X-Sbs-Gateway, value: gloo-edge}
    routes:
      - matchers: [{prefix: /}]
        routeAction:
          single:
            upstream: {name: backend, namespace: sbs-edge}
YAML
  k -n sbs-edge wait virtualservices.gateway.solo.io "$t" --for=jsonpath='{.status.statuses.gloo-system.state}'=Accepted --timeout=60s >/dev/null
}
# Wait until a gateway answers the host with the wanted code (config reaches Envoy over xDS).
wait_code() {  # <edge|kgw> <code>
  local i got
  for i in $(seq 1 30); do
    got="$(call "$1" "$t" | awk '{print $1}')"
    [ "$got" = "$2" ] && return 0
    sleep 1
  done
  echo "  $1 $t: still $got after 30s, want $2" >&2
  return 1
}
LABEL_KV="solomog.io/bundle: gloo-edge-kgateway-side-by-side"

case "$to" in
  to-kgateway)
    add_route; wait_code kgw 200; echo "  1. kgateway serves $t (Gloo Edge still does): $(call kgw "$t")"
    echo "  2. flip the load balancer or DNS for $t.sbs.test to kgateway"
    k -n sbs-edge delete virtualservices.gateway.solo.io "$t" --ignore-not-found >/dev/null
    wait_code edge 404; echo "  3. Gloo Edge no longer serves $t: $(call edge "$t")" ;;
  to-edge)
    add_vs; wait_code edge 200; echo "  1. Gloo Edge serves $t (kgateway still does): $(call edge "$t")"
    echo "  2. flip the load balancer or DNS for $t.sbs.test to Gloo Edge"
    k -n sbs-gw delete httproute "$t" --ignore-not-found >/dev/null
    wait_code kgw 404; echo "  3. kgateway no longer serves $t: $(call kgw "$t")" ;;
  both)
    add_route; add_vs; wait_code kgw 200; wait_code edge 200
    echo "  both serve $t: edge $(call edge "$t") | kgw $(call kgw "$t")" ;;
  *) echo "ERROR: want to-kgateway, to-edge or both, got: $to" >&2; exit 2 ;;
esac
