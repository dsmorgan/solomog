#!/usr/bin/env bash
# Start over: remove every Gateway API CRD (and so every Gateway API object) and the safe-upgrades
# policy, so the bundle's apply installs the legacy version again. Destructive: it refuses while
# Gateway API objects other than this bundle's exist (a real gateway's routes), unless FORCE=1.
#
#   CONTEXT=<kube-context> bash helpers/reset.sh
set -euo pipefail
: "${CONTEXT:?set CONTEXT to the kube context}"
k() { kubectl --context "$CONTEXT" "$@"; }
others=""
for r in gatewayclasses gateways httproutes grpcroutes referencegrants; do
  o="$(k get "$r.gateway.networking.k8s.io" -A -o json 2>/dev/null \
       | jq -r '.items[] | select(.metadata.labels["solomog.io/bundle"] != "gateway-api-upgrade-v06") | "\(.kind) \(.metadata.namespace // "-")/\(.metadata.name)"' || true)"
  [ -n "$o" ] && others="$others$o"$'\n'
done
if [ -n "$others" ] && [ "${FORCE:-}" != 1 ]; then
  echo "Refusing: these Gateway API objects aren't this bundle's and would be deleted:" >&2
  printf '%s' "$others" | sed 's/^/  /' >&2
  echo "Use a cluster without another gateway, or FORCE=1." >&2
  exit 1
fi
k delete validatingadmissionpolicybinding,validatingadmissionpolicy safe-upgrades.gateway.networking.k8s.io --ignore-not-found
k get crd -o name | grep 'gateway.networking.k8s.io$' | xargs -r kubectl --context "$CONTEXT" delete
k delete validatingwebhookconfiguration gateway-api-admission --ignore-not-found
k delete clusterrolebinding,clusterrole gateway-api-admission --ignore-not-found
k delete namespace gateway-system --ignore-not-found
echo "Reset. Apply the bundle again to install the legacy version and upgrade."
