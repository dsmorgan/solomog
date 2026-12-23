#!/usr/bin/env bash
# A tenant whose own child doesn't exist: Gloo Edge answers 404, kgateway answers 500 and reports
# ResolvedRefs=False on the parent. The tenant's shared route keeps working on both.
set -euo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"; . "$here/helpers/lib.sh"
cleanup() {
  k -n dlg-gw delete virtualservices.gateway.solo.io/t20-missing httproutes.gateway.networking.k8s.io/t20-missing \
    --ignore-not-found >/dev/null 2>&1 || true
}
trap cleanup EXIT
k apply -f - >/dev/null <<YAML
apiVersion: gateway.solo.io/v1
kind: VirtualService
metadata: {name: t20-missing, namespace: dlg-gw, labels: {$BUNDLE_LABEL, dlg/test: t20}}
spec:
  virtualHost:
    domains: [t20-missing.dlg.test]
    routes:
      - matchers: [{prefix: /anything/app}]
        delegateAction: {selector: {labels: {dlg/table: t20-nope}, namespaces: ["*"]}}
      - matchers: [{prefix: /anything/shared}]
        delegateAction: {selector: {labels: {dlg/table: inf-global}, namespaces: ["*"]}}
---
apiVersion: gateway.networking.k8s.io/v1
kind: HTTPRoute
metadata: {name: t20-missing, namespace: dlg-gw, labels: {$BUNDLE_LABEL, dlg/test: t20}}
spec:
  parentRefs: [{name: dlg}]
  hostnames: [t20-missing.dlg.test]
  rules:
    - matches: [{path: {type: PathPrefix, value: /anything/app}}]
      backendRefs: [{group: delegation.kgateway.dev, kind: label, name: t20-nope, namespace: all}]
    - matches: [{path: {type: PathPrefix, value: /anything/shared}}]
      backendRefs: [{group: delegation.kgateway.dev, kind: label, name: inf-global, namespace: all}]
YAML
fail=0
for gw in edge kgw; do
  wait_for 30 200 code "$gw" t20-missing /anything/shared/info || fail=1
  [ "$gw" = edge ] && want=404 || want=500
  got="$(code "$gw" t20-missing /anything/app/v1)"
  echo "  $gw: missing child $got (want $want), shared route still 200"
  [ "$got" = "$want" ] || fail=1
done
res="$(k -n dlg-gw get httproutes.gateway.networking.k8s.io t20-missing -o json | jq -r '.status.parents[0].conditions[]|select(.type=="ResolvedRefs")|"\(.status) \(.reason)"')"
echo "  kgateway parent ResolvedRefs: $res"
[ "$res" = "False BackendNotFound" ] || fail=1
[ "$fail" = 0 ] && echo "  ✓ 404 on Gloo Edge, 500 on kgateway; the other delegation is unaffected"
exit "$fail"
