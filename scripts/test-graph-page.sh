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
