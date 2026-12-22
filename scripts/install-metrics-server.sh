#!/usr/bin/env bash
set -euo pipefail
#
# Installs metrics-server into kube-system, so HorizontalPodAutoscalers on CPU or memory can
# read pod metrics (and `kubectl top` works).
#
# Usage: install-metrics-server.sh
# Env:
#   CLUSTER   cluster name (required unless CONTEXT is set); context via solomog_context
#   CONTEXT   kube context override (external / unregistered)
#
# Skips a cluster whose metrics API (v1beta1.metrics.k8s.io) is served by something other than
# this release, such as the EKS or GKE managed add-on. On vind it adds --kubelet-insecure-tls.

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=lib/target.sh
source "$REPO_DIR/scripts/lib/target.sh"

CLUSTER="${CLUSTER:-}"
solomog_require_cluster "$CLUSTER" metrics-server
CONTEXT="$(solomog_context "$CLUSTER")"
[[ -z "$CLUSTER" ]] && CLUSTER="${CONTEXT#vcluster-docker_}"

svc="$(kubectl --context "$CONTEXT" get apiservice v1beta1.metrics.k8s.io \
  -o jsonpath='{.spec.service.namespace}/{.spec.service.name}' 2>/dev/null || true)"
if [[ -n "$svc" && "$svc" != "kube-system/metrics-server" ]]; then
  echo "==> ${CONTEXT} already serves the metrics API from ${svc}; leaving it alone."
  exit 0
fi
if [[ -n "$svc" ]] && ! helm --kube-context "$CONTEXT" -n kube-system status metrics-server >/dev/null 2>&1; then
  echo "==> ${CONTEXT} already runs a metrics-server not installed by solomog; leaving it alone."
  exit 0
fi

insecure=false
case "$CONTEXT" in vcluster-docker_*) insecure=true ;; esac

echo "==> Installing metrics-server ${METRICS_SERVER_VERSION} into kube-system on ${CONTEXT}"
METRICS_SERVER_INSECURE_TLS="$insecure" SOLO_CONTEXT="$CONTEXT" helmfile sync \
  -f "$REPO_DIR/helmfiles/addons/metrics-server.yaml.gotmpl" \
  -e "${EDITION:-enterprise}" \
  --kube-context "$CONTEXT"

echo "==> Waiting for the metrics API"
for _ in $(seq 1 30); do
  if kubectl --context "$CONTEXT" top nodes >/dev/null 2>&1; then
    kubectl --context "$CONTEXT" top nodes
    exit 0
  fi
  sleep 5
done
echo "Warning: metrics-server is installed but the metrics API isn't answering yet." >&2
echo "         Check: kubectl --context ${CONTEXT} -n kube-system logs deploy/metrics-server" >&2
