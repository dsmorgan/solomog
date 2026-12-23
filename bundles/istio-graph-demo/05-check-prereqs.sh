#!/usr/bin/env bash
# Needs istiod and the Istio and Gateway API CRDs. This bundle doesn't install them.
set -euo pipefail
k() { kubectl --context "$CONTEXT" "$@"; }
if [ -z "$(k get deploy -A -l app=istiod -o name)" ] ||
   ! k get crd virtualservices.networking.istio.io gateways.gateway.networking.k8s.io >/dev/null 2>&1 ||
   ! k get gatewayclass istio >/dev/null 2>&1; then
  echo "ERROR: needs istiod, the Istio CRDs, and the Gateway API CRDs (GatewayClass istio)." >&2
  exit 1
fi
echo "    istiod and GatewayClass istio present"
