#!/usr/bin/env bash
# Both gateways are up and meshed: Gloo Edge's gateway-proxy runs istio-proxy and sds with
# istiod's version and cluster ID, kgateway's proxy runs them too, and every object is accepted.
set -euo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
. "$here/helpers/lib.sh"
fail=0

cid="$(k -n istio-system get deploy -l app=istiod -o json | jq -r '[.items[0].spec.template.spec.containers[] | select(.name=="discovery") | .env[]? | select(.name=="CLUSTER_ID") | .value][0] // "Kubernetes"')"
itag="$(k -n istio-system get deploy -l app=istiod -o json | jq -r '.items[0].spec.template.spec.containers[] | select(.name=="discovery") | .image | split(":") | last')"
echo "  istiod $itag, cluster $cid"

for sel in "gloo-system gloo=gateway-proxy" "sbs-gw gateway.networking.k8s.io/gateway-name=sbs"; do
  set -- $sel
  for p in $(k -n "$1" get pod -l "$2" --field-selector=status.phase=Running -o name); do
    got="$(k -n "$1" get "$p" -o json | jq -r '
      ([.spec.containers[] | select(.name=="istio-proxy")][0]) as $c
      | "\($c.image // "none" | split("@")[0] | split(":") | last) \([$c.env[]? | select(.name=="ISTIO_META_CLUSTER_ID") | .value][0] // "none") ready=\([.status.containerStatuses[].ready] | all) ctrs=\([.spec.containers[].name] | sort | join(","))"')"
    echo "  $1/${p#pod/}: $got"
    case "$got" in "$itag $cid ready=true"*istio-proxy*) case "$got" in *sds*) ;; *) fail=1 ;; esac ;; *) fail=1 ;; esac
  done
done

prog="$(k -n sbs-gw get gateway.gateway.networking.k8s.io sbs -o jsonpath='{.status.conditions[?(@.type=="Programmed")].status}')"
echo "  Gateway sbs Programmed=$prog"; [ "$prog" = True ] || fail=1
for r in tenant-b tenant-c; do
  acc="$(k -n sbs-gw get httproute "$r" -o jsonpath='{.status.parents[0].conditions[?(@.type=="Accepted")].status}')"
  echo "  HTTPRoute $r Accepted=$acc"; [ "$acc" = True ] || fail=1
done
for v in tenant-a tenant-c; do
  st="$(k -n sbs-edge get virtualservices.gateway.solo.io "$v" -o jsonpath='{.status.statuses.gloo-system.state}')"
  echo "  VirtualService $v $st"; [ "$st" = Accepted ] || fail=1
done

if [ "$fail" = 0 ]; then echo "  ✓ both gateways meshed and every object accepted"; else
  echo "  ✗ a proxy without istio-proxy/sds, or with cluster 'Kubernetes', means the mesh settings"
  echo "    didn't reach it: re-apply the bundle (Gloo Edge) or re-run kgateway:with-istio (kgateway)."
fi
exit "$fail"
