#!/usr/bin/env bash
# The bundle runs on Solo Enterprise for kgateway installed by the product, ideally in the
# production shape (KGATEWAY_HA=true) with metrics-server for the proxy HPA. This hook installs
# nothing; it stops early with the command to run when kgateway is missing.
set -euo pipefail
if ! kubectl --context "$CONTEXT" get gatewayclass enterprise-kgateway >/dev/null 2>&1; then
  echo "Error: enterprise kgateway isn't on ${CLUSTER}. Install it first:" >&2
  echo "  solomog kgateway metrics-server CLUSTER=${CLUSTER} KGATEWAY_HA=true" >&2
  exit 1
fi
ver="$(helm --kube-context "$CONTEXT" -n kgateway-system list -o json 2>/dev/null \
       | jq -r '.[] | select(.name=="kgateway") | .chart')"
echo "    kgateway release: ${ver:-<unknown>}"
if ! kubectl --context "$CONTEXT" get apiservice v1beta1.metrics.k8s.io >/dev/null 2>&1; then
  echo "    note: no metrics-server, so the proxy HPA stays at minReplicas. Add it with:"
  echo "          solomog metrics-server CLUSTER=${CLUSTER}"
fi
