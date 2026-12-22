#!/usr/bin/env bash
# Installs the legacy Gateway API (GWUP_FROM, default v0.6.0-rc1) the way clusters did in
# 2022-2023: client-side kubectl apply of standard-install.yaml, which in v0.x also brings the
# validating webhook and its admission server in gateway-system.
#
# Only on a cluster with no Gateway API CRDs. On any other cluster it says what's installed and
# does nothing: CRDs can't go backwards, and helpers/reset.sh is the way to start over.
set -euo pipefail
k() { kubectl --context "$CONTEXT" "$@"; }
from="${GWUP_FROM:-v0.6.0-rc1}"

have="$(k get crd gateways.gateway.networking.k8s.io -o jsonpath='{.metadata.annotations.gateway\.networking\.k8s\.io/bundle-version}' 2>/dev/null || true)"
if [ -n "$have" ]; then
  echo "Gateway API $have is already installed; not installing $from."
  case "$have" in v0.*) ;; *) echo "To rerun the upgrade from the start: CONTEXT=$CONTEXT bash helpers/reset.sh" ;; esac
  exit 0
fi
echo "Installing Gateway API $from (client-side apply, with its admission webhook)"
k apply -f "https://github.com/kubernetes-sigs/gateway-api/releases/download/$from/standard-install.yaml"
k -n gateway-system wait --for=condition=complete job --all --timeout=180s
# The Deployment has no readiness probe, so Available says little: probe the webhook itself with
# a server dry run of a GatewayClass, which it must admit.
probe() {
  local v=v1beta1
  k get --raw /apis/gateway.networking.k8s.io/v1beta1 >/dev/null 2>&1 || v=v1alpha2
  printf 'apiVersion: gateway.networking.k8s.io/%s\nkind: GatewayClass\nmetadata: {name: gwup-probe}\nspec: {controllerName: example.test/probe}\n' "$v" \
    | k apply --dry-run=server -f - >/dev/null 2>&1
}
ok=""
for _ in $(seq 1 30); do probe && { ok=1; break; }; sleep 3; done
if [ -n "$ok" ]; then
  echo "Admission webhook answering."
else
  # v0.5.x publishes its admission server for amd64 only; on an arm64 node it exits with
  # "exec format error", and the webhook (failurePolicy Fail) blocks every write.
  echo "The $from admission webhook isn't answering:"
  k -n gateway-system logs deploy/gateway-api-admission-server --tail=2 2>&1 | sed 's/^/  /' || true
  echo "Removing it so the scenario can go on without it (the v0.6.0-rc1 image is multi-arch)."
  k delete validatingwebhookconfiguration gateway-api-admission
fi
