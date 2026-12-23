#!/usr/bin/env bash
# Needs Gloo Edge and enterprise kgateway on the cluster. The gloo-edge-kgateway-side-by-side
# bundle installs that pair; this bundle only adds routes.
set -euo pipefail
k() { kubectl --context "$CONTEXT" "$@"; }
if ! k -n gloo-system get deploy gloo gateway-proxy >/dev/null 2>&1 ||
   ! k get gatewayclass enterprise-kgateway >/dev/null 2>&1; then
  echo "ERROR: needs both Gloo Edge and enterprise kgateway. Install them first:" >&2
  echo "  see: solomog bundles:show BUNDLE=gloo-edge-kgateway-side-by-side" >&2
  exit 1
fi
echo "    Gloo Edge and enterprise-kgateway present"
