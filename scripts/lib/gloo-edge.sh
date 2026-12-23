#!/usr/bin/env bash
# Install or upgrade the gloo-edge product from a bundle hook, through the same helmfile module
# `solomog gloo-edge` uses, so a bundle never carries its own `helm install` and its own version.
#
#   . "$SOLOMOG_LIB/gloo-edge.sh"
#   GLOO_EDGE_EXTAUTH=sidecar gloo_edge_sync "$CONTEXT" "$values_file"
#
# Reads from the environment: GLOO_EDGE_VERSION (versions.env, or a shell prefix for one run),
# the license (GLOO_EDGE_LICENSE_KEY, else GLOO_GATEWAY_LICENSE_KEY, else SOLO_LICENSE_KEY),
# GLOO_EDGE_EXTAUTH (standalone | sidecar | off), GLOO_EDGE_ISTIO (true → Istio sidecar
# certificates in gateway-proxy, read from the installed istiod), and EDITION (default enterprise).
# The values file is optional, is layered last, and must be an absolute path.

# gloo_edge_sync <context> [values-file]
gloo_edge_sync() {
  local ctx="$1" values="${2:-}"
  local repo edition
  repo="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
  edition="${EDITION:-enterprise}"

  if [ -z "${GLOO_EDGE_VERSION:-}" ]; then
    echo "ERROR: GLOO_EDGE_VERSION is empty. It comes from versions.env; run through solomog." >&2
    return 1
  fi
  if [ "$edition" = "enterprise" ] &&
     [ -z "${GLOO_EDGE_LICENSE_KEY:-${GLOO_GATEWAY_LICENSE_KEY:-${SOLO_LICENSE_KEY:-}}}" ]; then
    echo "ERROR: no Gloo Edge license. Set GLOO_GATEWAY_LICENSE_KEY in .env." >&2
    return 1
  fi
  if [ -n "$values" ] && [ "${values#/}" = "$values" ]; then
    echo "ERROR: gloo_edge_sync needs an absolute values path, got: $values" >&2
    return 1
  fi
  # Gloo Gateway installs the same chart into gloo-system under another release name.
  if helm --kube-context "$ctx" status gloo-gateway -n gloo-system >/dev/null 2>&1; then
    echo "ERROR: ${ctx} already has the gloo-gateway release in gloo-system; gloo-edge would collide." >&2
    return 1
  fi

  echo "    gloo-edge ${GLOO_EDGE_VERSION} (${edition}, extauth=${GLOO_EDGE_EXTAUTH:-standalone}, istio=${GLOO_EDGE_ISTIO:-false})${values:+ + $(basename "$values")}"
  # SOLO_CONTEXT: values/gloo-edge/istio.yaml.gotmpl reads istiod from this cluster.
  SOLO_CONTEXT="$ctx" GLOO_EDGE_VALUES="$values" helmfile sync \
    -f "$repo/helmfiles/products/gloo-edge.yaml.gotmpl" \
    -e "$edition" \
    --kube-context "$ctx"
}
