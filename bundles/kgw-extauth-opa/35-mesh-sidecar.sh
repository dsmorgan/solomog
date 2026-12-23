#!/usr/bin/env bash
# Only on a cluster where kgateway runs with Istio auto mTLS (solomog kgateway:with-istio, or
# KGATEWAY_ISTIO_MTLS=true). There the controller adds istio-proxy and sds containers to every
# gateway proxy, and the sidecar needs the mesh's image, cluster ID and mesh ID. solomog writes
# them to GatewayParameters/istio-mesh for the default GatewayClass; this bundle's Gateway is in
# its own class, so copy them onto its parameters. Without them, istiod rejects the sidecar's
# identity and the new proxy pods never become ready. Does nothing on a cluster without it.
set -euo pipefail
istio="$(kubectl --context "$CONTEXT" -n kgateway-system get gatewayparameters.gateway.kgateway.dev istio-mesh \
           -o jsonpath='{.spec.kube.istio}' 2>/dev/null || true)"
if [ -z "$istio" ]; then
  echo "    no GatewayParameters/istio-mesh: not an Istio auto-mTLS cluster, nothing to do"
  exit 0
fi
kubectl --context "$CONTEXT" -n kgwopa patch enterprisekgatewayparameters kgwopa-proxy \
  --type merge -p "{\"spec\":{\"kube\":{\"istio\":$istio}}}"
echo "    kgwopa-proxy: Istio sidecar settings copied from GatewayParameters/istio-mesh"
