#!/usr/bin/env bash
# Tests for the Istio model of `solomog graph` (lib/graph/products/istio.*). No cluster needed.
# geopa.json is the istio-graph-demo bundle as captured from a cluster; cases.yaml is written by hand.
set -euo pipefail
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib/graph/test/render.sh"
G=gateways.networking.istio.io; V=virtualservices.networking.istio.io; DR=destinationrules.networking.istio.io
AP=authorizationpolicies.security.istio.io; PA=peerauthentications.security.istio.io
SVC=backend:service; SE=serviceentry; ISTIOD=deploy:istio-system/istiod
# rel <source> <target>: the label drawn on that edge. into <target> / out <source>: what's on the other end.
rel() { q --arg s "$1" --arg t "$2" '[.elements[].data|select(.source==$s and .target==$t)|.rel]|join(" + ")'; }
into() { q --arg t "$1" '[.elements[].data|select(.target==$t)|.source]|sort|join(" ")'; }
out() { q --arg s "$1" '[.elements[].data|select(.source==$s)|.target]|sort|join(" ")'; }
# Every Istio object in a fixture has a node, or graph said it didn't draw it.
undrawn() { q --slurpfile f "$1" '([.elements[].data.name // empty|{key:.,value:1}]|from_entries) as $n
  | [$f[0].items[]|select((.apiVersion|test("istio\\.io/")) or .kind=="HTTPRoute" or .kind=="Gateway")|select($n[.metadata.name]|not)|.kind+" "+.metadata.name]|join(", ")'; }

echo "==> captured bundle"
render INPUT="$FIX/istio/geopa.json" STATUS=exported
assert_eq "exit 0" "$OUT_RC" 0
assert_integrity "bundle"
assert_eq "every Istio object is drawn" "$(undrawn "$FIX/istio/geopa.json")" ""
assert_contains "unused istio-remote class is reported" "$OUT_LOG" "not drawn: GatewayClass ×1"
assert_eq "nothing is missing" "$(q '[.elements[].data|select(.ghost)|.id]|join(" ")')" ""
assert_eq "istiod is the root" "$(nf $ISTIOD '[.root,.status]|tojson')" '[true,"ok"]'
assert_eq "istiod manages the Istio Gateway" "$(en $ISTIOD $G:istiodemo-gw/public manages)" 1
assert_eq "VirtualService attaches to its Gateway" "$(en $V:istiodemo-gw/shop $G:istiodemo-gw/public gateways)" 1
assert_eq "weighted subsets on the edge" "$(rel $V:istiodemo-gw/shop $DR:istiodemo-shop/catalog)" "v1 80% · v2 20%"
assert_eq "a host with a DestinationRule isn't also routed directly" "$(rel $V:istiodemo-gw/shop $SVC:istiodemo-shop/catalog)" ""
assert_eq "a host without one is routed directly" "$(en $V:istiodemo-gw/shop $SVC:istiodemo-shop/web route)" 1
assert_eq "DestinationRule to Service" "$(en $DR:istiodemo-shop/catalog $SVC:istiodemo-shop/catalog host)" 1
assert_eq "DestinationRule to ServiceEntry" "$(en $DR:istiodemo-shop/rates $SE:istiodemo-shop/rates host)" 1
assert_eq "mesh VirtualService hangs from istiod" "$(en $ISTIOD $V:istiodemo-shop/catalog-beta mesh)" 1
assert_eq "Gateway selects its Deployment only" "$(out $G:istiodemo-gw/public)" "deploy:istiodemo-gw/ingress"
assert_eq "gateway Deployment has its pod" "$(out deploy:istiodemo-gw/ingress | grep -c '^pod:istiodemo-gw/ingress-')" 1
assert_eq "Gateway API chain" "$(en gateway:istiodemo-gw/api gatewayclass:istio gatewayClassName)$(en gatewayclass:istio $ISTIOD controllerName)$(en $ISTIOD gateway:istiodemo-gw/api manages)" 111
assert_eq "HTTPRoute to Gateway and Service" "$(en httproute:istiodemo-shop/catalog gateway:istiodemo-gw/api parentRef)$(en httproute:istiodemo-shop/catalog $SVC:istiodemo-shop/catalog backendRef)" 11
assert_eq "HTTPRoute status" "$(nf httproute:istiodemo-shop/catalog .status)" ok
assert_eq "namespace policy is one node with its scope" "$(nf $PA:istiodemo-shop/strict '.label')" "strict
STRICT, namespace istiodemo-shop"
assert_eq "namespace policy points only at istiod" "$(out $PA:istiodemo-shop/strict)" "$ISTIOD"
assert_eq "workload policy covers both versions" "$(out $AP:istiodemo-shop/catalog-callers)" "deploy:istiodemo-shop/catalog-v1 deploy:istiodemo-shop/catalog-v2"
assert_eq "other workloads aren't drawn" "$(nf deploy:istiodemo-shop/client .id)$(nf deploy:istiodemo-shop/web .id)" absentabsent
assert_contains "mesh membership is in istiod's panel" "$(nf $ISTIOD '.detail["pods in the mesh"]|join("; ")')" "istiodemo-gw: 2 gateway; istiodemo-shop: 4 sidecar"

echo "==> written cases"
render INPUT="$FIX/istio/cases.yaml"
assert_eq "exit 0" "$OUT_RC" 0
assert_integrity "cases"
assert_eq "one ghost for each missing reference" "$(q '[.elements[].data|select(.ghost)|.id]|sort|join("\n")')" "backend:service:app/orders-canary
backend:service:app/retired
backend:service:other/web
deploy:app/app=retired
deploy:edge/istio=retired
gatewayclass:istio-waypoint
$G:edge/gone
$SE:app/web.app"
assert_eq "ghost Gateway keeps the Istio style" "$(nf $G:edge/gone '.kind + " " + .kindKey')" "Gateway istio/Gateway"
assert_eq "namespace.name isn't a Service host" "$(out $V:app/short-name)" "$SE:app/web.app"
assert_eq "host under a wildcard ServiceEntry" "$(en $V:app/api $SE:app/partner route)" 1
assert_eq "delegate" "$(en $V:app/web $V:app/api delegate)" 1
assert_eq "a delegate isn't bound to the mesh" "$(into $V:app/api)" "$V:app/web"
assert_eq "gateway and mesh binding together" "$(en $V:app/web $G:edge/public gateways)$(en $ISTIOD $V:app/web mesh)" 11
assert_eq "mirror" "$(en $V:app/web $SVC:other/web mirror)" 1
assert_eq "undefined subset is named" "$(nf $V:app/web '.detail["missing subsets"]|join(",")')" "v9 of web"
assert_eq "private DestinationRule isn't used across namespaces" "$(into $DR:edge/web-private)" ""
assert_eq "TLS secret by name in the panel" "$(nf $G:edge/public '.detail["TLS secrets"]|join(",")')" public-cert
assert_eq "mesh-wide policies point only at istiod" "$(out $PA:istio-system/default)/$(out telemetries.telemetry.istio.io:istio-system/logs)" "$ISTIOD/$ISTIOD"
assert_eq "mesh-wide scope in the label" "$(nf $PA:istio-system/default '.label|split("\n")[1]')" "STRICT, whole mesh"
assert_eq "wildcard DestinationRule is a scope" "$(into $DR:istio-system/everything)/$(out $DR:istio-system/everything)" "$ISTIOD/"
assert_eq "root namespace selector reaches other namespaces" "$(out envoyfilters.networking.istio.io:istio-system/web-headers)" "deploy:app/web"
assert_eq "empty ALLOW policy says what it does" "$(nf $AP:app/deny-all '.label|split("\n")[1]')" "ALLOW nothing, namespace app"
assert_eq "StatefulSet pods are one node" "$(out wasmplugins.extensions.istio.io:app/db-audit) $(nf pod:app/db-0 '.detail["pods selected"]')" "pod:app/db-0 2"
assert_eq "ServiceEntry selects its WorkloadEntry" "$(en $SE:app/legacy workloadentries.networking.istio.io:app/legacy-vm selects)" 1
assert_eq "waypoint without its class object is Istio's" "$(nf gateway:app/waypoint .product)" istio
assert_eq "Service uses the waypoint" "$(en $SVC:app/orders gateway:app/waypoint use-waypoint)" 1
assert_eq "policy targets the Service" "$(out $AP:app/orders-readers)" "$SVC:app/orders"
assert_eq "route bound to a Service" "$(en httproute:app/orders-mesh $SVC:app/orders parentRef)$(en httproute:app/orders-mesh $SVC:app/orders backendRef)" 11
assert_eq "a solo.io waypoint isn't Istio's" "$(nf gateway:app/not-istio .product)" kgateway
assert_eq "membership by kind" "$(nf $ISTIOD '.detail["pods in the mesh"]|join("; ")')" "app: 1 ambient, 2 sidecar"

if [ -x "$CHROME" ]; then
  page_state "$OUT_HTML" "" true > "$TEST_TMP/state"
  assert_eq "no script error" "$(jq -r .error "$TEST_TMP/state")" null
  assert_eq "unused: exactly what has no effect" "$(jq -r '.unused|join("\n")' "$TEST_TMP/state")" "$AP:app/selects-nothing
$DR:app/missing-host
$DR:edge/web-private
$V:app/lost-delegate
$V:app/no-gateway"
  assert_contains "legend tells the two Gateways apart" "$(jq -r .legend "$TEST_TMP/state")" "Gateway (Istio)"
else echo "  SKIP  page checks (Chrome not found)"; fi

echo "==> no istiod in the files"
awk 'BEGIN{RS="---\n";ORS="---\n"} !/name: istiod,/' "$FIX/istio/cases.yaml" > "$TEST_TMP/rootless.yaml"
render INPUT="$TEST_TMP/rootless.yaml"
assert_eq "exit 0" "$OUT_RC" 0
assert_integrity "rootless"
assert_eq "Gateways, mesh routes, and scope policies are the roots" "$(nf $G:edge/public .root)$(nf $V:app/short-name .root)$(nf $PA:istio-system/default .root)$(nf $V:app/no-gateway .root)" truetruetruefalse
if [ -x "$CHROME" ]; then
  assert_eq "the same objects are unused" "$(page_state "$OUT_HTML" "" true | jq '.unused|length')" 5
fi

echo "==> detection"
printf 'apiVersion: gateway.networking.k8s.io/v1\nkind: GatewayClass\nmetadata: {name: istio}\nspec: {controllerName: istio.io/gateway-controller}\n---\napiVersion: apps/v1\nkind: Deployment\nmetadata: {name: istiod, namespace: istio-system, labels: {app: istiod}}\nspec: {template: {spec: {containers: [{name: d, image: x}]}}}\n' > "$TEST_TMP/bare.yaml"
render INPUT="$TEST_TMP/bare.yaml"
assert_contains "istiod and its classes alone aren't a graph" "$OUT_LOG" "nothing to graph"
graph_test_done
