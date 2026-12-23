#!/usr/bin/env bash
# Hermetic tests for kgateway in `solomog graph`: three captured clusters, and cases.yaml for
# everything they don't have.
set -euo pipefail
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib/graph/test/render.sh"
K="$FIX/kgateway"
R=httproute; S=backend:service
EKTP=enterprisekgatewaytrafficpolicies.enterprisekgateway.solo.io
EKP=enterprisekgatewayparameters.enterprisekgateway.solo.io
TP=trafficpolicies.gateway.kgateway.dev
GE=gatewayextensions.gateway.kgateway.dev
BCP=backendconfigpolicies.gateway.kgateway.dev
RG=referencegrants.gateway.networking.k8s.io
BE=backends.gateway.kgateway.dev
DR=directresponses.gateway.kgateway.dev
# rel <source> <target>: the label drawn on the edge between two nodes
rel() { q --arg s "$1" --arg t "$2" '[.elements[].data|select(.source==$s and .target==$t)|.rel]|join(" | ")'; }
detail() { nf "$1" ".detail[\"$2\"]|if type==\"array\" then join(\"; \") else . end"; }
# every kgateway API object in a fixture is a node (these kinds are never skipped)
assert_all_drawn() {
  assert_eq "$1: every kgateway object is drawn" "$(jq -r --slurpfile d <(printf '%s' "$D") '
    ([$d[0].elements[].data|select((.source|not) and (.ghost|not))|{key:(.kind+" "+.ns+"/"+.name),value:1}]|from_entries) as $n
    | [.items[]|select(.apiVersion|test("kgateway|extauth.solo|ratelimit.solo|waf.solo"))|.kind+" "+.metadata.namespace+"/"+.metadata.name|select($n[.]|not)]|join(", ")' "$2")" ""
}

echo "==> delegation"
render INPUT="$K/delegation.json" STATUS=exported
assert_eq "exit 0" "$OUT_RC" 0
assert_integrity delegation; assert_all_drawn delegation "$K/delegation.json"
CTL=deploy:kgateway-system/enterprise-kgateway; GC=gatewayclass:enterprise-kgateway
assert_eq "Gateway → class → controller → Gateway" "$(en gateway:dlg-gw/dlg $GC gatewayClassName)$(en $GC $CTL controllerName)$(en $CTL gateway:dlg-gw/dlg manages)" 111
assert_eq "controller manages both Gateways" "$(en $CTL gateway:sbs-gw/sbs manages)" 1
assert_eq "one proxy pod per Gateway" "$(q '[.elements[].data|select(.rel=="pod")|.source]|sort|join(" ")')" "gateway:dlg-gw/dlg gateway:sbs-gw/sbs"
assert_eq "class parameters" "$(en $GC gatewayparameters.gateway.kgateway.dev:kgateway-system/istio-mesh parametersRef)" 1
assert_eq "child by label, with the path" "$(rel $R:dlg-gw/tenant-a $R:dlg-tenant-a/tenant-a)" "delegates /anything/app"
assert_eq "tenants don't cross" "$(en $R:dlg-gw/tenant-a $R:dlg-tenant-b/tenant-b delegates)" 0
assert_eq "shared child has both parents" "$(en $R:dlg-gw/tenant-a $R:dlg-shared/inf-global delegates)$(en $R:dlg-gw/tenant-b $R:dlg-shared/inf-global delegates)" 11
assert_eq "shared child counts its parents" "$(detail $R:dlg-shared/inf-global 'parent routes')" 2
assert_eq "child → Service in another namespace" "$(en $R:dlg-tenant-a/tenant-a $S:dlg-shared/backend backendRef)" 1
assert_eq "policy on one rule says which" "$(rel $EKTP:dlg-gw/parent-timeout $R:dlg-gw/tenant-a)" "targetRef: rule app"
assert_eq "policy on the whole route has a plain label" "$(rel $EKTP:dlg-tenant-b/tenant-b-timeout $R:dlg-tenant-b/tenant-b)" "targetRef"
assert_eq "overridden policy is inactive" "$(nf $EKTP:dlg-gw/parent-timeout .status)" bad
assert_contains "and says why" "$(detail $EKTP:dlg-gw/parent-timeout conditions)" "Attached=False — Overridden"
assert_eq "ambiguous name shows its namespace" "$(nf $R:dlg-tenant-a/tenant-a .label)" "tenant-a
(dlg-tenant-a)"
assert_eq "grant in use" "$(en $RG:dlg-shared/tenants $S:dlg-shared/backend permits)" 1
assert_eq "grant no route needs" "$(en $RG:dlg-shared/dlg-gw $S:dlg-shared/backend permits)$(detail $RG:dlg-shared/dlg-gw 'used by')" 0nothing
assert_eq "unused extensions wait for the checkbox" "$(nf deploy:kgateway-system/ext-auth-service-enterprise-kgateway .aux)" true
assert_eq "other controllers' classes stay out" "$(nf gatewayclass:istio .id)$(nf gatewayclass:gwup-legacy .id)" absentabsent
assert_contains "unused class is listed" "$OUT_LOG" "GatewayClass (no Gateway uses it) ×1"
DLG="$OUT_HTML"

echo "==> rate limit, session affinity"
render INPUT="$K/ratelimit.json" STATUS=exported
assert_integrity ratelimit; assert_all_drawn ratelimit "$K/ratelimit.json"
assert_eq "policy → RateLimitConfig" "$(en $EKTP:kgwrl/kgwrl ratelimitconfig:kgwrl/kgwrl entRateLimit)" 1
assert_eq "policy → its class's rate limiter" "$(en $EKTP:kgwrl/kgwrl deploy:kgateway-system/rate-limiter-kgwrl entRateLimit)" 1
assert_eq "class → its rate limiter" "$(en gatewayclass:kgwrl deploy:kgateway-system/rate-limiter-kgwrl extension)" 1
assert_eq "extension in use is visible" "$(nf deploy:kgateway-system/rate-limiter-kgwrl .aux)" false
assert_eq "RateLimitConfig state" "$(nf ratelimitconfig:kgwrl/kgwrl .status)" ok
assert_eq "class and Gateway parameters" "$(en gatewayclass:kgwrl $EKP:kgateway-system/kgwrl-extensions parametersRef)$(en gateway:kgwrl/kgwrl $EKP:kgwrl/kgwrl-proxy parametersRef)" 11
assert_contains "Secrets are names in the panel" "$(detail $EKP:kgateway-system/kgwrl-extensions secrets)" kgwrl-redis-auth
render INPUT="$K/session-affinity.json" STATUS=exported
assert_integrity session-affinity; assert_all_drawn session-affinity "$K/session-affinity.json"
assert_eq "route ← policy → extension → Service" "$(en $EKTP:sls/hash-extproc $R:sls/hash-extproc targetRef)$(en $EKTP:sls/hash-extproc $GE:sls/extproc-hash extProc)$(en $GE:sls/extproc-hash $S:sls/extproc-hash extProc)" 111
assert_eq "BackendConfigPolicy → Service" "$(en $BCP:sls/hash $S:sls/app-hash targetRef)" 1

echo "==> cases the clusters don't have"
render INPUT="$K/cases.yaml"
assert_eq "status isn't read from plain files" "$(nf $TP:shop/two-rules .status)" na
render INPUT="$K/cases.yaml" STATUS=exported
assert_eq "exit 0" "$OUT_RC" 0
assert_integrity cases
assert_eq "each class gets its own controller" "$(en gatewayclass:kgateway deploy:kgateway-system/kgateway controllerName)$(en gatewayclass:ent $CTL controllerName)$(en gatewayclass:ent deploy:kgateway-system/kgateway controllerName)$(en deploy:kgateway-system/kgateway gateway:ent/ent manages)" 1100
assert_contains "both versions" "$(cat "$DLG" "$OUT_HTML")" "kgateway (enterprise) 2.3.0 and v2.1.0"
assert_eq "controller with no ready pod" "$(nf deploy:kgateway-system/kgateway .status)" bad
assert_eq "ListenerSet chain" "$(en listenerset:shop/extra gateway:shop/web parentRef)$(en grpcroute:shop/grpc listenerset:shop/extra parentRef)" 11
assert_eq "TCPRoute and TLSRoute" "$(en tcproutes.gateway.networking.k8s.io:shop/tcp gateway:shop/web parentRef)$(en tlsroutes.gateway.networking.k8s.io:shop/tls gateway:shop/web parentRef)" 11
assert_eq "child by name and by *" "$(rel $R:shop/store $R:team/one)" "delegates /named +1"
assert_contains "child that names another parent" "$(rel $R:shop/store $R:team/picky)" "(child names other)"
assert_eq "missing child is a ghost" "$(nf $R:team/lost .ghost)$(en $R:shop/store $R:team/lost delegates)" true1
assert_contains "label that finds nothing" "$(detail $R:shop/store 'delegates to')" "routes labeled nolabel in this namespace: 0 found"
assert_contains "weights" "$(detail $R:shop/store rules)" "Service cart-v2:80 (weight 10)"
assert_contains "backend kind the graph doesn't read" "$(detail $R:shop/store rules)" "InferencePool llm"
assert_eq "route with an unresolved ref" "$(nf $R:shop/store .status)" bad
assert_eq "DirectResponse" "$(en $R:shop/store $DR:shop/healthy extensionRef)" 1
assert_eq "mirror to a missing Service" "$(en $R:shop/store $S:shop/audit mirror)$(nf $S:shop/audit .ghost)" 1true
assert_eq "Backend priority groups" "$(en $R:shop/store $BE:shop/payments backendRef)$(en $BE:shop/payments $BE:shop/pay-a priorityGroup)$(nf $BE:shop/pay-gone .ghost)" 11true
assert_eq "policy by label" "$(en $TP:shop/front $R:shop/store targetSelector)" 1
assert_eq "two rules of one route are one edge" "$(rel $TP:shop/two-rules $R:shop/store)" "targetRef: rule cart, pay"
assert_eq "listener and port sections" "$(rel listenerpolicies.gateway.kgateway.dev:shop/https-only gateway:shop/web) / $(rel backendtlspolicies.gateway.networking.k8s.io:shop/cart-tls $S:shop/cart)" "targetRef: listener https / targetRef: port http"
assert_eq "HTTPListenerPolicy" "$(en httplistenerpolicies.gateway.kgateway.dev:shop/legacy-listener gateway:shop/web targetRef)" 1
assert_eq "access log backend" "$(en listenerpolicies.gateway.kgateway.dev:shop/https-only $S:shop/otel accessLog)" 1
assert_eq "BackendConfigPolicy on Service and Backend" "$(en $BCP:shop/pool $S:shop/cart targetSelector)$(en $BCP:shop/pool $S:shop/cart-v2 targetSelector)$(en $BCP:shop/pool $BE:shop/pay-a targetRef)" 111
assert_eq "missing GatewayExtension is a ghost" "$(nf $GE:shop/gone-extension .ghost)$(en $TP:shop/front $GE:shop/gone-extension jwtAuth)" true1
assert_eq "policy target that doesn't exist" "$(nf $R:shop/no-such-route .ghost)" true
assert_eq "grant for a GatewayExtension's Service" "$(en $RG:security/from-shop $S:security/authz permits)" 1
assert_eq "grant for a certificate points at the Gateway" "$(en $RG:certs/shop-cert gateway:shop/web permits)" 1
assert_eq "policy named by a route filter" "$(en $R:ent/api $EKTP:ent/from-filter extensionRef)$(en $EKTP:ent/from-filter wafpolicy:ent/rules entWAF)$(en $EKTP:ent/from-filter deploy:kgateway-system/waf-server-ent entWAF)" 111
assert_eq "a disabled feature uses no extension" "$(en $EKTP:ent/auth-off deploy:kgateway-system/ext-auth-service-ent entExtAuth)$(nf deploy:kgateway-system/ext-auth-service-ent .aux)" 0true
assert_contains "extension the class doesn't run" "$(detail $EKTP:ent/auth-off 'served by')" "no Deployment for class ent"
assert_eq "rejected RateLimitConfig" "$(nf ratelimitconfig:ent/per-user .status)" bad
assert_eq "destination selector" "$(en $R:ent/api enterprisekgatewaydestinationselectors.enterprisekgateway.solo.io:ent/by-header backendRef)" 1
assert_eq "another product's objects stay out" "$(nf gateway:foreign/web .id)$(nf $R:foreign/theirs .id)$(nf $RG:foreign-app/theirs .id)" absentabsentabsent
assert_contains "and are listed" "$OUT_LOG" "ReferenceGrant (for another product's routes) ×1"
assert_not_contains "no Secret node" "$(q '[.elements[].data|select(.source|not)|.kind]|unique|join(" ")')" Secret
CASES="$OUT_HTML"

echo "==> more than 32 parents"
jq -n '{apiVersion:"v1",kind:"List",items:([{apiVersion:"gateway.networking.k8s.io/v1",kind:"Gateway",metadata:{name:"gw",namespace:"many"},spec:{gatewayClassName:"kgateway",listeners:[{name:"http",port:80,protocol:"HTTP"}]}}]
  + [range(40) as $i | {apiVersion:"gateway.networking.k8s.io/v1",kind:"HTTPRoute",metadata:{name:"p\($i)",namespace:"many"},spec:{parentRefs:[{name:"gw"}],rules:[{backendRefs:
      ([{group:"delegation.kgateway.dev",kind:"label",name:"all"}] + (if $i < 32 then [{group:"delegation.kgateway.dev",kind:"label",name:"some"}] else [] end))}]}}]
  + [("all","some") | {apiVersion:"gateway.networking.k8s.io/v1",kind:"HTTPRoute",metadata:{name:.,namespace:"many",labels:{"delegation.kgateway.dev/label":.}},spec:{rules:[{backendRefs:[{name:"app",port:80}]}]}}])}' > "$TEST_TMP/many.json"
render INPUT="$TEST_TMP/many.json"
assert_integrity many
assert_eq "a file render needs no GatewayClass" "$(q '[.elements[].data|select(.kind=="GatewayClass")]|length')" 0
assert_contains "40 parents gets the note" "$(detail $R:many/all note)" "40 parents"
assert_eq "32 parents doesn't" "$(detail $R:many/some note)" null

if [ -x "$CHROME" ]; then
  echo "==> page"
  page_state "$CASES" "" true > "$TEST_TMP/cases" & page_state "$DLG" "" true > "$TEST_TMP/dlg" & wait
  assert_eq "no script error" "$(jq -r .error "$TEST_TMP/cases")$(jq -r .error "$TEST_TMP/dlg")" nullnull
  assert_eq "exactly the unattached config is unused" "$(jq -r '.unused|map(sub("^.*:";""))|sort|join(" ")' "$TEST_TMP/cases")" \
    "certs/nobody ent/forgotten ent/spare shop/no-match shop/unused-response shop/wrong-target"
  assert_eq "delegated children are in use" "$(jq -r '.unused|map(sub("^.*:";""))|join(" ")' "$TEST_TMP/dlg")" dlg-shared/dlg-gw
  assert_eq "Gateway above route above child above Service" "$(jq --arg r "$R" '(.nodes|map({key:.id,value:.y})|from_entries) as $y
    | $y["gateway:dlg-gw/dlg"] < $y[$r+":dlg-gw/tenant-a"] and $y[$r+":dlg-gw/tenant-a"] < $y[$r+":dlg-tenant-a/tenant-a"] and $y[$r+":dlg-tenant-a/tenant-a"] < $y["backend:service:dlg-shared/backend"]' "$TEST_TMP/dlg")" true
else echo "  SKIP  page checks (Chrome not found)"; fi
graph_test_done
