#!/usr/bin/env bash
# Is the thing under test the shape we mean: classic Edge gateway-proxy with extauth as a
# sidecar in the same pod, Settings pointing at that sidecar, and the AuthConfig and
# VirtualService accepted. Fails only on what would make the later tests meaningless.
set -euo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
. "$here/helpers/lib.sh"
fail=0

echo "  kubernetes: $(k version -o json 2>/dev/null | jq -r '.serverVersion.gitVersion')"
helm_ver="$(helm --kube-context "$CONTEXT" -n "$GLOO_NS" list -o json 2>/dev/null | jq -r '.[] | select(.name=="gloo") | .chart')"
echo "  helm release: ${helm_ver:-<none>}"
[ -n "$helm_ver" ] || { echo "  ✗ no gloo release in gloo-system. Run: solomog apply BUNDLE=gloo-edge-extauth-opa CLUSTER=<cluster>"; exit 1; }

if ! k -n "$GLOO_NS" rollout status deploy/gateway-proxy --timeout=60s >/dev/null 2>&1; then
  echo "  ✗ gateway-proxy not ready"; exit 1
fi

containers="$(k -n "$GLOO_NS" get deploy gateway-proxy -o jsonpath='{range .spec.template.spec.containers[*]}{.name}{" "}{end}')"
echo "  gateway-proxy containers: $containers"
case " $containers " in
  *" extauth "*) echo "  ✓ extauth runs as a sidecar in the gateway-proxy pod" ;;
  *) echo "  ✗ no extauth container in gateway-proxy (check global.extensions.extAuth.envoySidecar)"; fail=1 ;;
esac

for c in gateway-proxy extauth; do
  img="$(k -n "$GLOO_NS" get deploy gateway-proxy -o jsonpath="{.spec.template.spec.containers[?(@.name==\"$c\")].image}")"
  res="$(k -n "$GLOO_NS" get deploy gateway-proxy -o jsonpath="{.spec.template.spec.containers[?(@.name==\"$c\")].resources}")"
  echo "  $c: ${img%%@*}  resources=${res:-<none>}"
done
echo "    An extauth container with no CPU request gets the lowest CPU weight on a busy node, and"
echo "    an HPA on pod CPU utilization can't compute a value for the pod."

ref="$(k -n "$GLOO_NS" get settings default -o jsonpath='{.spec.extauth.extauthzServerRef.name}')"
timeout="$(k -n "$GLOO_NS" get settings default -o jsonpath='{.spec.extauth.requestTimeout}')"
echo "  Settings extauthzServerRef: ${ref:-<none>}  requestTimeout: ${timeout:-<unset, 200ms>}"
[ "$ref" = extauth-sidecar ] || { echo "  ✗ Settings don't point at the extauth-sidecar Upstream"; fail=1; }

conc="$(k -n "$GLOO_NS" exec deploy/gateway-proxy -c gateway-proxy -- wget -qO- http://127.0.0.1:19000/server_info 2>/dev/null \
        | jq -r '.command_line_options.concurrency')"
echo "  envoy worker threads (concurrency): $conc on a $(k -n "$GLOO_NS" get deploy gateway-proxy -o jsonpath='{.spec.template.spec.containers[?(@.name=="gateway-proxy")].resources.limits.cpu}') CPU limit"

for obj in "authconfig edgeopa" "virtualservice edgeopa"; do
  # shellcheck disable=SC2086
  st="$(k -n "$APP_NS" get $obj -o jsonpath='{.status.statuses.gloo-system.state}' 2>/dev/null || true)"
  echo "  $obj: ${st:-<none>}"
  case "$st" in Accepted) ;; *) echo "  ✗ $obj not Accepted. Check: kubectl -n $APP_NS get $obj -o yaml"; fail=1 ;; esac
done

[ "$fail" = 0 ] && echo "  ✓ preflight ok"
exit "$fail"
