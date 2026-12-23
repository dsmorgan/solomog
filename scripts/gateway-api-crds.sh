#!/usr/bin/env bash
# Install the upstream Gateway API CRDs at a product's validated version, server-side,
# and never downgrade. A server dry run goes first, so an upgrade that can't apply cleanly (a v0.x
# install) changes nothing. Called from helmfile presync hooks (istio, kgateway, gloo-gateway).
#
#   gateway-api-crds.sh <kube-context> <version> <product> [standard|experimental]
#
# The channel defaults to standard. A cluster that has the experimental channel keeps it, whatever
# the product asks for: standard would drop fields in use, such as HTTPRoute sessionPersistence.
#
# If a newer bundle is already installed (another product on the cluster wanted it), keep it
# and warn: downgrading CRDs under a running controller drops fields it may be using, and
# Gateway API 1.5+ ships a safe-upgrades admission policy that refuses older CRDs anyway.
# Messages go to stdout because helmfile's showlogs prints only a hook's stdout.
set -eu
ctx="${1:?kube context}" want="${2:?Gateway API version}" product="${3:-this product}" channel="${4:-standard}"
case "$channel" in standard|experimental) ;; *) echo "ERROR: Gateway API channel '$channel': want standard or experimental"; exit 1 ;; esac
want="${want#v}"
have="$(kubectl --context "$ctx" get crd gateways.gateway.networking.k8s.io \
  -o jsonpath='{.metadata.annotations.gateway\.networking\.k8s\.io/bundle-version}' 2>/dev/null || true)"
have="${have#v}"
have_channel="$(kubectl --context "$ctx" get crd httproutes.gateway.networking.k8s.io \
  -o jsonpath='{.metadata.annotations.gateway\.networking\.k8s\.io/channel}' 2>/dev/null || true)"
if [ "$have_channel" = experimental ] && [ "$channel" = standard ]; then
  echo "NOTE: Gateway API v$have is installed from the experimental channel; staying on that channel."
  channel=experimental
elif [ "$have_channel" = standard ] && [ "$channel" = experimental ]; then
  echo "ERROR: the experimental channel was requested, but the cluster has standard Gateway API v$have."
  echo "  Gateway API's safe-upgrades admission policy refuses that switch. Use a new cluster, or"
  echo "  delete validatingadmissionpolicy/safe-upgrades.gateway.networking.k8s.io first."
  exit 1
fi
if [ -n "$have" ] && [ "$have" != "$want" ] &&
   [ "$(printf '%s\n%s\n' "$have" "$want" | sort -V | tail -1)" = "$have" ]; then
  echo "WARNING: Gateway API v$have is already installed; keeping it. $product is"
  echo "         validated against v$want, so this combination is outside its support matrix."
  exit 0
fi
url="https://github.com/kubernetes-sigs/gateway-api/releases/download/v$want/$channel-install.yaml"
# Dry run first: over a v0.x install the apply fails part-way (a CRD still stored at a version
# the new bundle drops) and leaves old and new CRDs mixed. Stop before changing anything.
if ! out="$(kubectl --context "$ctx" apply --server-side --dry-run=server -f "$url" 2>&1)"; then
  echo "ERROR: Gateway API v$want doesn't apply over the installed v${have:-?}; nothing changed:"
  echo "$out" | grep -vE 'serverside-applied|^Warning: failed to migrate' | cut -c1-300 | sed 's/^/  /'
  echo "  A v0.x install needs a storage migration and its webhook removed first:"
  echo "  CONTEXT=$ctx bash bundles/gateway-api-upgrade-v06/helpers/upgrade-gateway-api.sh $want"
  exit 1
fi
if kubectl --context "$ctx" get validatingwebhookconfiguration gateway-api-admission >/dev/null 2>&1; then
  echo "WARNING: the v0.x webhook gateway-api-admission is still installed. It keeps validating"
  echo "         Gateway API writes and blocks them when its server is down; remove it (see"
  echo "         bundles/gateway-api-upgrade-v06)."
fi
kubectl --context "$ctx" apply --server-side -f "$url"
