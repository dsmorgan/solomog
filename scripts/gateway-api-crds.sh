#!/usr/bin/env bash
# Install the upstream Gateway API standard CRDs at a product's validated version, server-side,
# and never downgrade. Called from helmfile presync hooks (istio, kgateway, gloo-gateway).
#
#   gateway-api-crds.sh <kube-context> <version> <product>
#
# If a newer bundle is already installed (another product on the cluster wanted it), keep it
# and warn: downgrading CRDs under a running controller drops fields it may be using, and
# Gateway API 1.5+ ships a safe-upgrades admission policy that refuses older CRDs anyway.
# Messages go to stdout because helmfile's showlogs prints only a hook's stdout.
set -eu
ctx="${1:?kube context}" want="${2:?Gateway API version}" product="${3:-this product}"
want="${want#v}"
have="$(kubectl --context "$ctx" get crd gateways.gateway.networking.k8s.io \
  -o jsonpath='{.metadata.annotations.gateway\.networking\.k8s\.io/bundle-version}' 2>/dev/null || true)"
have="${have#v}"
if [ -n "$have" ] && [ "$have" != "$want" ] &&
   [ "$(printf '%s\n%s\n' "$have" "$want" | sort -V | tail -1)" = "$have" ]; then
  echo "WARNING: Gateway API v$have is already installed; keeping it. $product is"
  echo "         validated against v$want, so this combination is outside its support matrix."
  exit 0
fi
kubectl --context "$ctx" apply --server-side -f \
  "https://github.com/kubernetes-sigs/gateway-api/releases/download/v$want/standard-install.yaml"
