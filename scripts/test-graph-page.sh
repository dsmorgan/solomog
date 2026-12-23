#!/usr/bin/env bash
# Hermetic tests for what the page does with a graph (filter, path highlighting, grouping, labels),
# and for the parts of ReferenceGrants, UDPRoutes, and DaemonSets that several products share.
set -euo pipefail
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib/graph/test/render.sh"
R=httproute; S=backend:service; RG=referencegrants.gateway.networking.k8s.io
detail() { nf "$1" ".detail[\"$2\"]|if type==\"array\" then join(\"; \") else . end"; }

echo "==> grants, UDPRoute, DaemonSet"
render INPUT="$FIX/shared.yaml" STATUS=exported
assert_eq "exit 0" "$OUT_RC" 0; assert_integrity shared
assert_eq "grant names the route that uses it" "$(detail $RG:back/from-mesh 'used by')" "HTTPRoute front/mesh → Service api"
assert_eq "grant says any route in the namespace may" "$(detail $RG:back/from-mesh from)" "any HTTPRoute in front"
assert_eq "Istio draws its grant" "$(nf $RG:back/from-mesh .product) $(en $RG:back/from-mesh $S:back/api permits)" "istio 1"
assert_eq "grant for both products lists both routes" "$(detail $RG:back/from-both 'used by')" "HTTPRoute both-a/kgw → Service api; HTTPRoute both-b/mesh → Service api"
assert_eq "and highlights both" "$(nf $RG:back/from-both '[.uses[].from]|join(" ")')" "$R:both-a/kgw $R:both-b/mesh"
assert_eq "UDPRoute → Service" "$(en udproutes.gateway.networking.k8s.io:front/dns $S:front/dns backendRef)" 1
assert_eq "Istio gateway as a DaemonSet" "$(en gateways.networking.istio.io:mesh/edge daemonsets.apps:mesh/edge selector)" 1
assert_eq "DaemonSet pods aren't drawn twice" "$(q '[.elements[].data|select(.rel=="selector" and (.target|startswith("pod:")))]|length')" 0
assert_eq "DaemonSet readiness" "$(nf daemonsets.apps:mesh/edge '.status+" "+.detail.ready')" "bad 1/2"

echo "==> cases from the phase 3 review"
G="$FIX/page"
# one <name> [VAR=value...]: render a fixture into $TEST_TMP/<name>.html, .log and .data
one() { local n="$1"; shift; render "$@"; mv "$OUT_HTML" "$TEST_TMP/$n.html"; printf '%s' "$OUT_LOG" > "$TEST_TMP/$n.log"; printf '%s' "$D" > "$TEST_TMP/$n.data"; }
one script INPUT="$G/script-in-annotation.yaml" & one grants INPUT="$G/grant-per-tenant.json" &
one rules INPUT="$G/policy-per-rule.json" & one subset INPUT="$G/one-subset-differs.json" & wait
one two INPUT="$G/two-controllers.json" STATUS=exported & one undrawn INPUT="$G/agentgateway-undrawn.json" &
one same INPUT="$G/same-name-policies.json" & one mesh INPUT="$G/mesh-policy.json" & one hidden INPUT="$G/only-unused-matches.yaml" FILTER=lonely & wait
assert_eq "config can't close the script element" "$(grep -c '</script>' "$TEST_TMP/script.html")" "$(grep -c '</script>' "$TEST_TMP/mesh.html")"
D="$(cat "$TEST_TMP/two.data")"
assert_eq "a route one of two controllers rejected isn't active" "$(q '[.elements[].data|select(.kind=="HTTPRoute")|.status]|unique|join(" ")')" bad
assert_contains "and the panel says which" "$(q '[.elements[].data|select(.kind=="HTTPRoute")|.detail["status by product"][]?]|join(" ")')" "istio: inactive"
assert_contains "what agentgateway doesn't draw is reported" "$(cat "$TEST_TMP/undrawn.log")" "not drawn for agentgateway: ReferenceGrant ×1, TCPRoute ×1, TLSRoute ×1, UDPRoute ×1"
assert_eq "each node has its own YAML" "$(sed -n 's/^window\.SOLOMOG_YAML=\(.*\);$/\1/p' "$TEST_TMP/same.html" | jq -r 'to_entries[]|select(.key|startswith("wafpolicy:"))|.value|[.raw,.clean]|all(test("kind: WAFPolicy"))')" true

echo "==> filter on the command line"
render INPUT="$FIX/kgateway/delegation.json" STATUS=exported FILTER=sbs
assert_contains "matches are counted" "$OUT_LOG" "filter 'sbs':"
assert_eq "the page starts with it" "$(q .filter)" sbs
FILTERED="$OUT_HTML"
render INPUT="$FIX/kgateway/delegation.json" STATUS=exported FILTER=no-such-thing
assert_contains "no match is reported" "$OUT_LOG" "matches no namespace or bundle. Showing everything."
assert_contains "with the names to choose from" "$OUT_LOG" "dlg-shared"
assert_eq "and not applied" "$(q .filter)" ""
DLG="$OUT_HTML"
assert_eq "bundle comes from the label" "$(nf $RG:dlg-shared/tenants .bundle)" gloo-edge-kgateway-delegation

# 12 tenants like the ones a delegation migration creates; tenant 3 also has a policy.
jq -n '{apiVersion:"v1",kind:"List",items:([
  {apiVersion:"gateway.networking.k8s.io/v1",kind:"Gateway",metadata:{name:"gw",namespace:"edge"},spec:{gatewayClassName:"kgateway",listeners:[{name:"http",port:80,protocol:"HTTP"}]}},
  {apiVersion:"v1",kind:"Service",metadata:{name:"shared",namespace:"edge"},spec:{ports:[{port:80}]}},
  {apiVersion:"gateway.kgateway.dev/v1alpha1",kind:"TrafficPolicy",metadata:{name:"only-3",namespace:"edge"},spec:{targetRefs:[{group:"gateway.networking.k8s.io",kind:"HTTPRoute",name:"t3"}]}}]
  + [range(0;12) | ("t"+tostring) as $t
     | {apiVersion:"gateway.networking.k8s.io/v1",kind:"HTTPRoute",metadata:{name:$t,namespace:"edge"},spec:{parentRefs:[{name:"gw"}],rules:[{backendRefs:[{name:"shared",port:80},{name:$t,port:80}]}]}},
       {apiVersion:"v1",kind:"Service",metadata:{name:$t,namespace:"edge"},spec:{ports:[{port:80}]}}])}' > "$TEST_TMP/tenants.json"
render INPUT="$TEST_TMP/tenants.json"
TEN="$OUT_HTML"

[ -x "$CHROME" ] || { echo "  SKIP  page checks (Chrome not found)"; graph_test_done; exit; }
echo "==> page"
page_state "$FILTERED" > "$TEST_TMP/sbs" &
page_state "$DLG" > "$TEST_TMP/dlg" &
FILTER_TEXT=zzz page_state "$DLG" > "$TEST_TMP/none" &
FILTER_TEXT=dlg-tenant-a page_state "$DLG" > "$TEST_TMP/ta" &
wait
PICK=$RG:dlg-shared/tenants page_state "$DLG" > "$TEST_TMP/grant" &
PICK=$R:dlg-tenant-a/tenant-a page_state "$DLG" > "$TEST_TMP/child" &
PICK=$R:edge/t5 page_state "$TEN" > "$TEST_TMP/t5" &
page_state "$TEN" > "$TEST_TMP/ten" &
wait
has() { jq -r --arg id "$2" --arg f "${3:-nodes}" 'if $f=="path" then (.path|index($id)!=null) else any(.nodes[];.id==$id) end' "$TEST_TMP/$1"; }
for f in sbs dlg none ta grant child t5 ten; do assert_eq "$f: no script error" "$(jq -r .error "$TEST_TMP/$f")" null; done

assert_eq "filter keeps matches, drops the rest" "$(has sbs $R:sbs-gw/tenant-b)$(has sbs $R:dlg-gw/tenant-a)" truefalse
assert_eq "filter keeps the control plane, dimmed" "$(jq -r '.nodes[]|select(.id=="gatewayclass:enterprise-kgateway").classes' "$TEST_TMP/sbs")" context
assert_eq "filter on a child keeps its parent and Gateway" "$(has ta $R:dlg-gw/tenant-a)$(has ta gateway:dlg-gw/dlg)" truetrue
assert_eq "but not another tenant on the shared Service" "$(has ta $R:dlg-tenant-b/tenant-b)$(has ta $R:dlg-shared/inf-global)" falsefalse
assert_contains "a filter with no match says so" "$(jq -r .legend "$TEST_TMP/none")" "nothing in this view matches"

assert_eq "selecting a grant highlights its routes" "$(jq -r '.path|join(" ")' "$TEST_TMP/grant")" "$S:dlg-shared/backend $R:dlg-tenant-a/tenant-a $R:dlg-tenant-b/tenant-b $RG:dlg-shared/tenants"
assert_eq "and only their edges" "$(jq -r '.pathEdges|length' "$TEST_TMP/grant")" 3
assert_eq "a route's path goes up to the Gateway" "$(has child gateway:dlg-gw/dlg path)$(has child $R:dlg-gw/tenant-a path)" truetrue
assert_eq "and takes in the parent's policy" "$(has child enterprisekgatewaytrafficpolicies.enterprisekgateway.solo.io:dlg-gw/parent-timeout path)" true
assert_eq "and leaves out the other tenant and Gateway" "$(has child $R:dlg-tenant-b/tenant-b path)$(has child gateway:sbs-gw/sbs path)" falsefalse
assert_eq "and shows the grant it needs" "$(has child $RG:dlg-shared/tenants path)" true

assert_eq "look-alikes become one node" "$(jq -r '[.nodes[]|select(.members>0)|.label]|sort|join(" ")' "$TEST_TMP/ten")" "HTTPRoute ×11 Service ×11"
assert_eq "the odd one out stays separate" "$(has ten $R:edge/t3)$(has ten $S:edge/t3)" truetrue
assert_eq "what they share stays one node" "$(has ten $S:edge/shared)" true
assert_eq "picking a member draws it by itself" "$(has t5 $R:edge/t5)$(has t5 $S:edge/t5) $(jq -r '[.nodes[]|select(.members>0)|.members]|unique|tojson' "$TEST_TMP/t5")" "truetrue [10]"
assert_eq "its path skips the group" "$(jq -r '[.path[]|select(startswith("__group"))]|length' "$TEST_TMP/t5")" 0
assert_eq "a small graph isn't grouped" "$(jq '[.nodes[]|select(.members>0)]|length' "$TEST_TMP/dlg")" 0

echo "==> page, cases from the phase 3 review"
page_state "$TEST_TMP/script.html" > "$TEST_TMP/p-script" & page_state "$TEST_TMP/rules.html" > "$TEST_TMP/p-rules" &
page_state "$TEST_TMP/subset.html" > "$TEST_TMP/p-subset" & page_state "$TEST_TMP/hidden.html" > "$TEST_TMP/p-hidden" & wait
page_state "$TEST_TMP/grants.html" > "$TEST_TMP/p-grants" &
T3="$(jq -r '[.elements[].data|select(.kind=="HTTPRoute" and .ns=="t3")][0].id' "$TEST_TMP/grants.data")"
PICK="$T3" page_state "$TEST_TMP/grants.html" > "$TEST_TMP/p-t3" &
PICK=peerauthentications.security.istio.io:istio-system/default page_state "$TEST_TMP/mesh.html" > "$TEST_TMP/p-meshpol" &
PICK=$R:app/r page_state "$TEST_TMP/mesh.html" > "$TEST_TMP/p-meshroute" & wait
groups() { jq -r '[.nodes[]|select(.members>0)|.label]|sort|join(", ")' "$TEST_TMP/$1"; }
assert_eq "a page with a script in its config still draws" "$(jq -r '.nodes|length > 0' "$TEST_TMP/p-script")" true
assert_eq "a policy on the whole route isn't grouped with rule policies" "$(jq '[.nodes[]|select(.members==12)]|length' "$TEST_TMP/p-rules")" 0
assert_eq "a route to another subset stays out of the group" "$(groups p-subset)" "VirtualService ×11"
assert_not_contains "a tenant without a grant isn't grouped with the others" "$(groups p-grants)" "×12"
assert_contains "the others are" "$(groups p-grants)" "HTTPRoute ×11"
assert_eq "a route picked from a group brings its grant" "$(jq -r '[.path[]|select(startswith("referencegrants"))]|length' "$TEST_TMP/p-t3")" 1
PA=peerauthentications.security.istio.io
assert_eq "a route's path has the mesh and namespace policies" "$(has p-meshroute $PA:istio-system/default path)$(has p-meshroute $PA:app/strict path)" truetrue
assert_eq "a mesh policy's path has the Gateway and route" "$(has p-meshpol gateway:is/igw path)$(has p-meshpol $R:app/r path)" truetrue
assert_eq "a filter that matches only unused config shows it" "$(jq -r '[.nodes[]|select(.id|test("lonely"))]|length' "$TEST_TMP/p-hidden")" 1

echo "==> combined views"
# One route per product to the same Service, plus an Istio policy for that Service's namespace.
cat "$FIX/shared.yaml" > "$TEST_TMP/views.yaml"
cat >> "$TEST_TMP/views.yaml" <<'Y'
---
apiVersion: gateway.solo.io/v1
kind: Gateway
metadata: {name: gateway-proxy, namespace: gloo-system}
spec: {bindPort: 8080, httpGateway: {}, proxyNames: [gateway-proxy]}
---
apiVersion: gateway.solo.io/v1
kind: VirtualService
metadata: {name: old, namespace: gloo-system}
spec: {virtualHost: {domains: ["*"], routes: [{matchers: [{prefix: /}], routeAction: {single: {kube: {ref: {name: api, namespace: back}, port: 80}}}}]}}
---
apiVersion: apps/v1
kind: Deployment
metadata: {name: rate-limit, namespace: gloo-system, labels: {gloo: rate-limit}}
spec: {selector: {matchLabels: {gloo: rate-limit}}, template: {metadata: {labels: {gloo: rate-limit}}, spec: {containers: [{name: rate-limit, image: "rate-limit:1", env: [{name: REDIS_URL, value: "redis:6379"}]}]}}}
---
apiVersion: apps/v1
kind: Deployment
metadata: {name: redis, namespace: gloo-system, labels: {gloo: redis}}
spec: {selector: {matchLabels: {gloo: redis}}, template: {metadata: {labels: {gloo: redis}}, spec: {containers: [{name: redis, image: "redis:8"}]}}}
---
apiVersion: v1
kind: Service
metadata: {name: redis, namespace: gloo-system}
spec: {selector: {gloo: redis}, ports: [{port: 6379}]}
---
apiVersion: security.istio.io/v1
kind: PeerAuthentication
metadata: {name: strict, namespace: back}
spec: {mtls: {mode: STRICT}}
---
apiVersion: apps/v1
kind: Deployment
metadata: {name: istiod, namespace: istio-system, labels: {app: istiod}}
spec: {selector: {matchLabels: {app: istiod}}, template: {metadata: {labels: {app: istiod}}, spec: {containers: [{name: discovery, image: "docker.io/istio/pilot:1.28.10"}]}}}
Y
render INPUT="$TEST_TMP/views.yaml" VIEW="Gloo Edge, kgateway"
V="$OUT_HTML"
assert_eq "VIEW takes names as the page shows them" "$(q .view)" "gloo-edge,kgateway"
assert_not_contains "and doesn't warn" "$OUT_LOG" "warn: VIEW"
assert_eq "rate limiter → the Redis it names" "$(en deploy:gloo-system/rate-limit deploy:gloo-system/redis REDIS_URL)" 1
render INPUT="$TEST_TMP/views.yaml" VIEW=kgateway,nope
assert_contains "an unknown view is reported" "$OUT_LOG" "nothing here for 'nope'. Views on this graph: gloo-edge,istio,kgateway"
click() { printf "document.querySelector('[data-view=\"%s\"]').click();" "$@"; }
page_state "$V" > "$TEST_TMP/v-two" &
RUN_JS="$(click all kgateway)" page_state "$V" > "$TEST_TMP/v-one" &
RUN_JS="$(click all kgateway istio)" page_state "$V" > "$TEST_TMP/v-add" &
RUN_JS="$(click kgateway gloo-edge)" page_state "$V" > "$TEST_TMP/v-none" & wait
RUN_JS="$(click istio)" page_state "$V" > "$TEST_TMP/v-every" &
PICK=$S:back/api page_state "$V" > "$TEST_TMP/v-api" &
page_state "$V" all true > "$TEST_TMP/v-all" & wait
on() { jq -r '.on + (.error // "")' "$TEST_TMP/$1"; }
assert_eq "VIEW starts with both" "$(on v-two)" "Gloo Edge kgateway"
assert_eq "and hides the third" "$(has v-two gateway:edge/kgw)$(has v-two virtualservices.gateway.solo.io:gloo-system/old)$(has v-two $R:front/mesh)" truetruefalse
assert_eq "from all, a click narrows to one" "$(on v-one)" kgateway
assert_eq "the next click adds one" "$(on v-add)" "kgateway Istio"
assert_eq "removing the last goes back to all" "$(on v-none)" all
assert_eq "so does adding every one" "$(on v-every)" all
assert_eq "what both use sits under both" "$(jq '[.nodes[]|select(.id=="backend:service:back/api")|.y][0] > ([.nodes[]|select(.id|test("route|virtualservice"))|.y]|max)' "$TEST_TMP/v-two")" true
assert_contains "a hidden namespace policy is still named" "$(jq -r .detail "$TEST_TMP/v-api")" "Istio: PeerAuthentication strict (STRICT, namespace back)"
assert_contains "and said to be hidden" "$(jq -r .detail "$TEST_TMP/v-api")" "hidden in this view"
assert_eq "node labels don't run into each other" "$(jq -r '.labelsCollide' "$TEST_TMP/v-all")" false

echo "==> edges and labels"
page_state "$DLG" kgateway > "$TEST_TMP/k" 
assert_eq "no label is hidden on a small graph" "$(jq .crowded "$TEST_TMP/k")" 0
# A row of nodes with an edge between its ends: the edge has to bend.
render INPUT="$FIX/row.yaml"
page_state "$OUT_HTML" > "$TEST_TMP/row"
assert_eq "row: no script error" "$(jq -r .error "$TEST_TMP/row")" null
assert_eq "no edge runs through a node" "$(jq -r .through "$TEST_TMP/row")" 0
assert_eq "because one bends" "$(jq '.bowed|length > 0' "$TEST_TMP/row")" true
graph_test_done
