#!/usr/bin/env bash
# On an Istio auto-mTLS cluster (GatewayParameters/istio-mesh present), every kgwopa proxy pod
# runs istio-proxy and sds next to Envoy, all ready, with the sidecar on istiod's version and
# cluster ID. Skips on a cluster without the mesh.
set -euo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
. "$here/helpers/lib.sh"

want="$(k -n "$EXT_NS" get gatewayparameters.gateway.kgateway.dev istio-mesh -o json 2>/dev/null \
        | jq -r '.spec.kube.istio.istioProxyContainer | "\(.image.registry)/\(.image.repository):\(.image.tag) \(.istioMetaClusterId)"' || true)"
if [ -z "$want" ]; then
  echo "  skip: no GatewayParameters/istio-mesh (kgateway isn't running with Istio auto mTLS)"
  exit 0
fi
echo "  want sidecar: $want"
fail=0
for p in $(proxy_pods); do
  got="$(k -n "$APP_NS" get pod "$p" -o json | jq -r '
    ([.spec.containers[] | select(.name=="istio-proxy")][0]) as $c
    | "\($c.image // "none") \([$c.env[]? | select(.name=="ISTIO_META_CLUSTER_ID") | .value][0] // "none") ready=\([.status.containerStatuses[].ready] | all) ctrs=\([.spec.containers[].name] | join(","))"')"
  echo "  $p: $got"
  case "$got" in "$want ready=true"*sds*) ;; *) fail=1 ;; esac
done
if [ "$fail" = 0 ]; then
  echo "  ✓ proxies run the mesh sidecar with istiod's version and cluster ID"
else
  echo "  ✗ re-apply the bundle: 35-mesh-sidecar.sh copies istio-mesh onto kgwopa-proxy. Not ready"
  echo "    with cluster 'Kubernetes' means istiod rejected the sidecar's identity."
fi
exit "$fail"
