#!/usr/bin/env bash
# Objects like the ones a v0.x cluster holds: a GatewayClass no controller here owns (a route
# converter's), a Gateway, HTTPRoutes written at v1beta1 and at v1alpha2, and a ReferenceGrant
# at v1alpha2. Only while the legacy install is in place; after the upgrade they're left alone.
set -euo pipefail
k() { kubectl --context "$CONTEXT" "$@"; }
have="$(k get crd gateways.gateway.networking.k8s.io -o jsonpath='{.metadata.annotations.gateway\.networking\.k8s\.io/bundle-version}' 2>/dev/null || true)"
case "$have" in
  v0.*) ;;
  *) echo "Gateway API is ${have:-not installed}, not v0.x: legacy objects not (re)written."; exit 0 ;;
esac
# v0.5 serves HTTPRoute only at v1alpha2 and has no ReferenceGrant in its standard channel;
# v0.6 adds v1beta1 and ReferenceGrant.
rv=v1beta1
k get --raw /apis/gateway.networking.k8s.io/v1beta1 >/dev/null 2>&1 || rv=v1alpha2
grant=""
k get crd referencegrants.gateway.networking.k8s.io >/dev/null 2>&1 && grant=1
k apply -f - <<YAML
apiVersion: gateway.networking.k8s.io/$rv
kind: GatewayClass
metadata: {name: gwup-legacy, labels: {solomog.io/bundle: gateway-api-upgrade-v06}}
spec: {controllerName: example.test/route-converter}
---
apiVersion: gateway.networking.k8s.io/$rv
kind: Gateway
metadata: {name: gwup, namespace: gwup-a, labels: {solomog.io/bundle: gateway-api-upgrade-v06}}
spec:
  gatewayClassName: gwup-legacy
  listeners: [{name: http, port: 8080, protocol: HTTP, allowedRoutes: {namespaces: {from: All}}}]
---
apiVersion: gateway.networking.k8s.io/$rv
kind: HTTPRoute
metadata: {name: tenant-1, namespace: gwup-a, labels: {solomog.io/bundle: gateway-api-upgrade-v06}}
spec:
  parentRefs: [{name: gwup}]
  hostnames: [tenant-1.gwup.test]
  rules: [{matches: [{path: {type: PathPrefix, value: /app}}], backendRefs: [{name: app, port: 80}]}]
---
apiVersion: gateway.networking.k8s.io/$rv
kind: HTTPRoute
metadata: {name: tenant-2, namespace: gwup-b, labels: {solomog.io/bundle: gateway-api-upgrade-v06}}
spec:
  parentRefs: [{name: gwup, namespace: gwup-a}]
  hostnames: [tenant-2.gwup.test]
  rules: [{backendRefs: [{name: app, namespace: gwup-a, port: 80}]}]
---
apiVersion: gateway.networking.k8s.io/v1alpha2
kind: HTTPRoute
metadata: {name: tenant-3, namespace: gwup-b, labels: {solomog.io/bundle: gateway-api-upgrade-v06}}
spec:
  parentRefs: [{name: gwup, namespace: gwup-a}]
  hostnames: [tenant-3.gwup.test]
  rules: [{backendRefs: [{name: app, namespace: gwup-a, port: 80}]}]
YAML
[ -n "$grant" ] && k apply -f - <<YAML
apiVersion: gateway.networking.k8s.io/v1alpha2
kind: ReferenceGrant
metadata: {name: from-gwup-b, namespace: gwup-a, labels: {solomog.io/bundle: gateway-api-upgrade-v06}}
spec:
  from: [{group: gateway.networking.k8s.io, kind: HTTPRoute, namespace: gwup-b}]
  to: [{group: "", kind: Service}]
YAML
echo "Stored versions before the upgrade:"
k get crd -o custom-columns=CRD:.metadata.name,STORED:.status.storedVersions,BUNDLE:.metadata.annotations.gateway\\.networking\\.k8s\\.io/bundle-version | grep -E 'CRD|gateway.networking'
