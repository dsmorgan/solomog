#!/usr/bin/env bash
# Needs Istio (sidecar mode) and enterprise kgateway with Istio auto mTLS, both installed before
# this bundle: solomog kgateway:with-istio. Gloo Edge is installed or re-synced by the next hook.
set -euo pipefail
k() { kubectl --context "$CONTEXT" "$@"; }
if ! k -n istio-system get deploy -l app=istiod -o name 2>/dev/null | grep -q .; then
  echo "ERROR: no istiod in istio-system. Install Istio and kgateway first:" >&2
  echo "  ISTIO_VERSION=1.28.10 solomog kgateway:with-istio CLUSTER=$CLUSTER ISTIO_EDITION=community" >&2
  exit 1
fi
if ! k get gatewayclass enterprise-kgateway >/dev/null 2>&1; then
  echo "ERROR: no GatewayClass enterprise-kgateway. Install enterprise kgateway with Istio first:" >&2
  echo "  ISTIO_VERSION=1.28.10 solomog kgateway:with-istio CLUSTER=$CLUSTER ISTIO_EDITION=community" >&2
  exit 1
fi
if ! k -n kgateway-system get gatewayparameters.gateway.kgateway.dev istio-mesh >/dev/null 2>&1; then
  echo "ERROR: kgateway isn't running with Istio auto mTLS (no GatewayParameters/istio-mesh)." >&2
  echo "  Re-run: solomog kgateway:with-istio CLUSTER=$CLUSTER ISTIO_EDITION=community" >&2
  exit 1
fi
echo "    istiod, enterprise-kgateway and istio-mesh present"
