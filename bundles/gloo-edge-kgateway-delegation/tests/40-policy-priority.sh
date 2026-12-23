#!/usr/bin/env bash
# Who wins when parent and child both set a policy field. Default: the child. With the annotation
# kgateway.dev/inherited-policy-priority: ShallowMergePreferParent on the parent route: the parent.
# The delegation.kgateway.dev/ spelling of that annotation, which some docs use, does nothing.
set -euo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"; . "$here/helpers/lib.sh"
cleanup() { k delete httproutes.gateway.networking.k8s.io,enterprisekgatewaytrafficpolicies.enterprisekgateway.solo.io -n dlg-gw -l dlg/test=t40 --wait=false >/dev/null 2>&1 || true; }
trap cleanup EXIT
policy() {  # <name> <timeout> <targets>
  cat <<YAML
---
apiVersion: enterprisekgateway.solo.io/v1alpha1
kind: EnterpriseKgatewayTrafficPolicy
metadata: {name: $1, namespace: dlg-gw, labels: {$BUNDLE_LABEL, dlg/test: t40}}
spec:
  targetRefs: [$3]
  timeouts: {request: $2}
YAML
}
ref() { echo "{group: gateway.networking.k8s.io, kind: HTTPRoute, name: $1}"; }
{
  for v in default kgateway delegation; do
    case "$v" in default) ann="{}" ;; kgateway) ann="{kgateway.dev/inherited-policy-priority: ShallowMergePreferParent}" ;;
      delegation) ann="{delegation.kgateway.dev/inherited-policy-priority: ShallowMergePreferParent}" ;; esac
    cat <<YAML
---
apiVersion: gateway.networking.k8s.io/v1
kind: HTTPRoute
metadata: {name: t40-$v, namespace: dlg-gw, labels: {$BUNDLE_LABEL, dlg/test: t40}, annotations: $ann}
spec:
  parentRefs: [{name: dlg}]
  hostnames: [t40-$v.dlg.test]
  rules:
    - matches: [{path: {type: PathPrefix, value: /anything/t40}}]
      backendRefs: [{group: delegation.kgateway.dev, kind: label, name: t40}]
YAML
  done
  cat <<YAML
---
apiVersion: gateway.networking.k8s.io/v1
kind: HTTPRoute
metadata: {name: t40-child, namespace: dlg-gw, labels: {$BUNDLE_LABEL, dlg/test: t40, delegation.kgateway.dev/label: t40}}
spec:
  rules:
    - matches: [{path: {type: PathPrefix, value: /anything/t40}}]
      backendRefs: [{name: backend, namespace: dlg-shared, port: 80}]
---
apiVersion: gateway.networking.k8s.io/v1beta1
kind: ReferenceGrant
metadata: {name: dlg-gw, namespace: dlg-shared, labels: {$BUNDLE_LABEL}}
spec: {from: [{group: gateway.networking.k8s.io, kind: HTTPRoute, namespace: dlg-gw}], to: [{group: "", kind: Service, name: backend}]}
YAML
  policy t40-parent 7s "$(ref t40-default), $(ref t40-kgateway), $(ref t40-delegation)"
  policy t40-child 3s "$(ref t40-child)"
} | k apply -f - >/dev/null
ms() { probe kgw "t40-$1" /anything/t40 | awk '{print $4}'; }
fail=0
check() { if wait_for 30 "$2" ms "$1"; then echo "  $1: ${2} ms ($3)"; else fail=1; fi; }
check default 3000 "child wins"
check kgateway 7000 "parent wins"
check delegation 3000 "annotation ignored, child wins"
[ "$fail" = 0 ] && echo "  ✓ kgateway.dev/inherited-policy-priority decides; the other spelling is ignored"
exit "$fail"
