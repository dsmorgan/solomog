#!/usr/bin/env bash
# Needs enterprise kgateway, and the experimental Gateway API channel for HTTPRoute sessionPersistence.
set -euo pipefail
: "${CONTEXT:?}"
kubectl --context "$CONTEXT" get gatewayclass enterprise-kgateway >/dev/null 2>&1 || {
  echo "ERROR: no enterprise-kgateway class: solomog kgateway CLUSTER=<c>"; exit 1; }
ch="$(kubectl --context "$CONTEXT" get crd httproutes.gateway.networking.k8s.io -o jsonpath='{.metadata.annotations.gateway\.networking\.k8s\.io/channel}')"
[ "$ch" = experimental ] || {
  echo "ERROR: Gateway API is on the $ch channel; this bundle needs experimental. On a new cluster:"
  echo "  KGATEWAY_GATEWAY_API_CHANNEL=experimental solomog kgateway CLUSTER=<c>"; exit 1; }
