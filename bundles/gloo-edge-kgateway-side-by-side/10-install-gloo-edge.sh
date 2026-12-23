#!/usr/bin/env bash
# Install or re-sync Gloo Edge Enterprise in classic mode with the extauth sidecar and Istio
# sidecar certificates (GLOO_EDGE_ISTIO=true): the gateway-proxy pod gets istio-proxy and sds
# containers, and Settings turn on Istio auto mTLS. Reuses the public gloo-edge-extauth-opa
# hook, so its EDGEOPA_* knobs (replicas, CPU, Envoy concurrency) work here too. The Gloo Edge
# rate limiter is on by default here (EDGEOPA_RATE_LIMIT=false turns it off): with it, Gloo Edge
# also reports status on RateLimitConfigs, the one CRD both products share.
# Version: GLOO_EDGE_VERSION (versions.env). License: GLOO_GATEWAY_LICENSE_KEY in .env.
set -euo pipefail
hook="../gloo-edge-extauth-opa/10-install-gloo-edge.sh"
if [ ! -f "$hook" ]; then
  echo "ERROR: $hook not found (this bundle reuses the gloo-edge-extauth-opa install hook)." >&2
  exit 1
fi
export EDGEOPA_RATE_LIMIT="${EDGEOPA_RATE_LIMIT:-true}"
GLOO_EDGE_ISTIO=true exec bash "$hook"
