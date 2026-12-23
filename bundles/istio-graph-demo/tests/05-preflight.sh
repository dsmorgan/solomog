#!/usr/bin/env bash
# Every pod is ready, the pods in the shop have sidecars, and the Gateway API Gateway is programmed.
set -euo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"; . "$here/helpers/lib.sh"
for ns in gw shop partner; do
  k -n "istiodemo-$ns" wait deploy --all --for=condition=Available --timeout=90s >/dev/null
done
k -n istiodemo-gw wait gateways.gateway.networking.k8s.io/api --for=condition=Programmed --timeout=60s >/dev/null
bare="$(k -n istiodemo-shop get pods -o json | jq '[.items[]|select([.spec.containers[],.spec.initContainers[]?]|any(.name=="istio-proxy")|not)]|length')"
check "every shop pod has a sidecar" "$bare" 0
