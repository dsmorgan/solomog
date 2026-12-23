#!/usr/bin/env bash
# Hermetic tests for the Gloo Edge half of `solomog graph` (lib/graph/products/gloo-edge.jq).
#   shared-routetable.json  captured from a cluster: two tenants that delegate to one shared RouteTable
#   cases.yaml              written by hand: what that cluster doesn't have
set -euo pipefail
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib/graph/test/render.sh"
G=gateways.gateway.solo.io:gloo-system VS=virtualservices.gateway.solo.io RT=routetables.gateway.solo.io
UP=upstreams.gloo.solo.io SVC=backend:service DEP=deploy:gloo-system AC=authconfigs.enterprise.gloo.solo.io
HG=httpgateways.gateway.solo.io:gloo-system TG=tcpgateways.gateway.solo.io:gloo-system UG=upstreamgroups.gloo.solo.io

# from <source> <rel>: the targets of one relation, names only, sorted
from() { q --arg s "$1" --arg r "$2" '[.elements[].data|select(.source==$s and (.relation // .rel)==$r)|.target|split(":")|last]|sort|join(" ")'; }
row() { nf "$1" ".detail[\"$2\"]|if type==\"array\" then join(\" | \") else . end"; }
# every Gloo Edge object in the input has a node, or is counted in the "not drawn" line
assert_all_drawn() {
  assert_eq "$1: every Gloo Edge object is drawn or listed" "$(q -c --slurpfile l "$2" '
    ([.elements[].data|select(.source|not)|select(.ghost|not)|{key:(.rtype+" "+.ns+"/"+.name),value:1}]|from_entries) as $d
    | [$l[]|select((.apiVersion|test("^(gateway|gloo|enterprise\\.gloo|ratelimit)\\.solo\\.io/")) and .kind!="Proxy")
       | select([.kind,.metadata.namespace,.metadata.name] as [$k,$ns,$n] | any($d|keys[]; endswith(" "+$ns+"/"+$n) and
           startswith(({Settings:"settings",AuthConfig:"authconfigs",Proxy:"proxies"}[$k] // ($k|ascii_downcase|if startswith("matchable") then ltrimstr("matchable") else . end)+"s")+"."))|not)
       | .kind+" "+.metadata.name]')" "[]"
}

echo "==> captured cluster"
render INPUT="$FIX/gloo-edge/shared-routetable.json" STATUS=exported
assert_eq "exit 0" "$OUT_RC" 0
assert_integrity "captured"
jq -c '.items[]' "$FIX/gloo-edge/shared-routetable.json" > "$TEST_TMP/captured"; assert_all_drawn "captured" "$TEST_TMP/captured"
assert_contains "subtitle" "$(cat "$OUT_HTML")" "Gloo Edge (enterprise) 1.22.9"
assert_eq "only Gloo Edge is drawn" "$(q '[.elements[].data|select(.product)|.product]|unique|join(" ")')" gloo-edge
assert_eq "no ghosts" "$(q '[.elements[].data|select(.ghost)]|length')" 0
assert_eq "gloo manages the Gateway" "$(en $DEP/gloo $G/gateway-proxy manages)" 1
assert_eq "plain Gateway takes the VirtualServices without TLS" "$(from $G/gateway-proxy 'takes all')" "dlg-gw/tenant-a dlg-gw/tenant-b edgeopa/edgeopa sbs-edge/tenant-a sbs-edge/tenant-c"
assert_eq "TLS Gateway takes none of them" "$(from $G/gateway-proxy-ssl 'takes all')" ""
assert_eq "tenant-a delegates to its own table and the shared one" "$(from $VS:dlg-gw/tenant-a 'delegates by selector')" "dlg-shared/inf-global dlg-tenant-a/tenant-a"
assert_eq "tenant-b delegates to its own table and the shared one" "$(from $VS:dlg-gw/tenant-b 'delegates by selector')" "dlg-shared/inf-global dlg-tenant-b/tenant-b"
assert_eq "RouteTable to Upstream" "$(from $RT:dlg-shared/inf-global routeAction)" dlg-shared/backend
assert_eq "Upstream to Service, in another namespace" "$(from $UP:sbs-edge/backend kube)" sbs-backend/backend
assert_eq "VirtualService to AuthConfig" "$(from $VS:edgeopa/edgeopa extauth)" edgeopa/edgeopa
assert_eq "both Gateways share one proxy" "$(from $G/gateway-proxy proxy)=$(from $G/gateway-proxy-ssl proxy)" "gloo-system/gateway-proxy=gloo-system/gateway-proxy"
assert_eq "proxy has one pod" "$(q '[.elements[].data|select(.rel=="pod")]|length')" 1
assert_eq "proxy sidecars" "$(row $DEP/gateway-proxy sidecars)" "extauth | sds | istio-proxy"
assert_eq "Settings to its extauth and rate limit servers" "$(from settings.gloo.solo.io:gloo-system/default 'extauth server') $(from settings.gloo.solo.io:gloo-system/default 'rate limit server')" "gloo-system/extauth-sidecar gloo-system/rate-limit"
assert_eq "used rate limiter isn't aux, redis is" "$(nf $DEP/rate-limit .aux)$(nf $DEP/redis .aux)" falsetrue
assert_eq "accepted" "$(nf $VS:dlg-gw/tenant-a .status)" ok
assert_eq "Warning has its own status" "$(nf $UP:gloo-system/extauth .status)" warn
assert_contains "Warning shows its reason" "$(row $UP:gloo-system/extauth status)" "references the service 'extauth' which does not exist"
assert_eq "another workload in the input isn't drawn" "$(nf deploy:edgeopa/edgeopa-client .id)" absent
assert_eq "repeated names carry the namespace" "$(nf $VS:dlg-gw/tenant-a .label) $(nf $VS:dlg-gw/tenant-b .label)" "dlg-gw/tenant-a tenant-b"
assert_contains "undrawn objects are listed" "$OUT_LOG" "not drawn: Pod ×3, Service ×3"
CAPTURED="$OUT_HTML"

echo "==> hand-written cases"
render INPUT="$FIX/gloo-edge/cases.yaml" STATUS=exported
assert_eq "exit 0" "$OUT_RC" 0
assert_integrity "cases"
ruby -ryaml -rjson -e 'YAML.load_stream(File.read(ARGV[0])).each { |d| puts JSON.generate(d) }' "$FIX/gloo-edge/cases.yaml" > "$TEST_TMP/cases"; assert_all_drawn "cases" "$TEST_TMP/cases"
assert_contains "Proxy is listed" "$OUT_LOG" "not drawn: Proxy ×1"
echo "  -- Gateway to VirtualService"
assert_eq "by name: takes one, keeps the missing one" "$(from $G/by-name virtualServices)" "shop/gone shop/storefront"
assert_contains "by name: TLS mismatch is explained" "$(row $G/by-name virtualServices)" "not taken, VirtualService shop/secure"
assert_eq "TLS: only VirtualServices with an sslConfig in a watched namespace" "$(from $G/tls 'takes all')" shop/secure
assert_eq "by label and namespace" "$(from $G/by-label virtualServiceSelector)" team-a/api
assert_eq "by expression" "$(from $G/by-expression virtualServiceExpressions)" "shop/storefront team-a/api"
assert_eq "inline hybrid: HTTP and TCP" "$(from $G/hybrid-inline 'takes all') $(from $G/hybrid-inline tcpHost)" "shop/secure shop/db"
assert_eq "inline hybrid ignores its delegated gateways" "$(from $G/hybrid-inline delegatedTcpGateways)" ""
assert_eq "hybrid: matchable gateways, without the TLS one" "$(from $G/hybrid delegatedHttpGateways) $(from $G/hybrid delegatedTcpGateways)" "gloo-system/internal gloo-system/raw"
assert_eq "matchable HTTP gateway to VirtualService" "$(from $HG/internal virtualServiceSelector)" shop/storefront
assert_eq "matchable TCP gateway to Service" "$(from $TG/raw tcpHost)" shop/web
assert_eq "TCP Gateway to Upstream and UpstreamGroup" "$(from $G/tcp tcpHost)" "shop/canary shop/db"
assert_eq "Gateway that gloo doesn't read has no edges" "$(q '[.elements[].data|select(.source|strings|test("stray/stray"))]|length')$(nf gateways.gateway.solo.io:stray/stray .root)" 0false
echo "  -- delegation"
assert_eq "by ref, inline name, and missing" "$(from $VS:shop/storefront delegates)" "team-a/by-inline team-a/by-ref team-a/missing"
assert_eq "missing RouteTable is a ghost" "$(nf $RT:team-a/missing '[.ghost,.kind]|tojson')" '[true,"RouteTable"]'
assert_eq "by expression, and nothing from this VirtualService's own namespace" "$(from $VS:shop/storefront 'delegates by selector')" "team-a/by-ref team-b/nested"
assert_contains "selector that matches nothing" "$(row $VS:shop/storefront routes)" "/nothing → RouteTables with team=nobody in *: matches nothing"
assert_contains "selector without namespaces looks in its own" "$(row $VS:shop/storefront routes)" "/own → RouteTables with team=a in shop: matches nothing"
assert_eq "nested RouteTable" "$(from $RT:team-a/by-ref 'delegates by selector')" team-b/nested
echo "  -- destinations"
assert_eq "Upstream without a namespace uses the VirtualService's" "$(from $VS:shop/secure routeAction)" shop/static
assert_eq "UpstreamGroup, and a Service straight from a route" "$(from $VS:shop/storefront routeAction)" "shop/canary shop/web"
assert_eq "UpstreamGroup members" "$(from $UG:shop/canary destination)" "shop/static shop/web"
assert_eq "weighted route, one Upstream missing" "$(from $VS:team-a/api routeAction) $(nf $UP:shop/lost .ghost)" "shop/db shop/lost true"
assert_eq "missing Service is a ghost" "$(nf $SVC:shop/db .ghost)" true
assert_eq "static and AWS Upstreams stop there" "$(row $UP:shop/static host) $(row $UP:shop/lambda host) $(q '[.elements[].data|select(.source|strings|test("shop/(static|lambda)$"))]|length')" "legacy.example.com:443 region us-east-1 | Lambda hello 0"
echo "  -- attached config"
assert_eq "AuthConfigs, one of them missing" "$(from $VS:shop/storefront extauth)" "shop/no-such-auth shop/oidc"
assert_eq "missing AuthConfig keeps the Gloo Edge style" "$(nf $AC:shop/no-such-auth '[.ghost,.kindKey]|tojson')" '[true,"gloo-edge/AuthConfig"]'
assert_eq "RateLimitConfig" "$(en $VS:shop/storefront ratelimitconfig:shop/per-user rateLimitConfigs)" 1
assert_eq "options by reference" "$(from $VS:shop/storefront delegateOptions)" "shop/cors shop/no-such-option shop/retries"
assert_eq "AuthConfig inside a RouteOption" "$(from routeoptions.gateway.solo.io:shop/retries extauth)" shop/oidc
assert_contains "panel says which matcher uses a config" "$(row $VS:shop/storefront routes)" "= /pay POST → UpstreamGroup shop/canary [extauth AuthConfig shop/no-such-auth]"
assert_eq "secrets by name only" "$(row $AC:shop/oidc secrets)" shop/oidc-client
echo "  -- proxy and servers"
assert_eq "proxyNames picks the proxy" "$(from $G/tls proxy)" gloo-system/edge-proxy
assert_eq "native sidecar counts, an init container doesn't" "$(row $DEP/edge-proxy sidecars)" "sds | istio-proxy"
assert_eq "extauth Deployment is reached through the Settings" "$(from $SVC:gloo-system/extauth selects)$(nf $DEP/extauth .aux)" gloo-system/extauthfalse
echo "  -- status"
assert_eq "Warning" "$(nf $VS:shop/storefront .status) $(row $VS:shop/storefront status)" "warn Warning (gloo-system): warning: route table team-a.missing missing"
assert_eq "numeric state, old single form" "$(nf $VS:team-a/api .status) $(row $VS:team-a/api status)" "bad Rejected (gateway): domain conflict"
assert_eq "numeric state, per namespace" "$(nf $G/by-name .status)" ok
assert_eq "upper-case state" "$(nf ratelimitconfig:shop/per-user .status)" ok
assert_contains "what the Proxy reports" "$(row $VS:shop/secure status)" "Proxy.edge-proxy_gloo-system=Rejected: bad cert"
assert_eq "no status" "$(nf $RT:team-a/by-ref .status)" na
CASES="$OUT_HTML"

if [ -x "$CHROME" ]; then
  echo "==> page"
  page_state "$CASES" "" true > "$TEST_TMP/all" & page_state "$CASES" > "$TEST_TMP/used" & page_state "$CAPTURED" > "$TEST_TMP/cap" & wait
  assert_eq "no script error" "$(jq -r .error "$TEST_TMP/all")$(jq -r .error "$TEST_TMP/used")$(jq -r .error "$TEST_TMP/cap")" nullnullnull
  assert_eq "exactly these are unused" "$(jq -r '.unused|map(split(":")|last)|sort|join(" ")' "$TEST_TMP/all")" \
    "elsewhere/unwatched gloo-system/buffers gloo-system/http gloo-system/internal-tls gloo-system/shop-idle-80 stray/stray team-b/legacy team-b/orphan"
  assert_eq "unused Upstream and its Service are out of the default view" "$(jq '[.nodes[].id|select(test("idle"))]|length' "$TEST_TMP/used")" 0
  assert_eq "captured: only the Upstream of the absent extauth is unused" "$(jq -r '.unused|join(" ")' "$TEST_TMP/cap")" "$UP:gloo-system/extauth"
  assert_eq "top-down: Gateway, VirtualService, RouteTable, Upstream, Service" "$(jq -r '(.nodes|map({key:.id,value:.y})|from_entries) as $y
    | [$y["gateways.gateway.solo.io:gloo-system/gateway-proxy"], $y["virtualservices.gateway.solo.io:dlg-gw/tenant-b"], $y["routetables.gateway.solo.io:dlg-shared/inf-global"],
       $y["upstreams.gloo.solo.io:dlg-shared/backend"], $y["backend:service:dlg-shared/backend"]] | . == (unique) and length == 5' "$TEST_TMP/cap")" true
  assert_contains "legend tells the kinds apart" "$(jq -r .legend "$TEST_TMP/cap")" "VirtualService (Gloo Edge)"
else echo "  SKIP  page checks (Chrome not found)"; fi

echo "==> files without status, and part of a config"
render INPUT="$FIX/gloo-edge/cases.yaml"
assert_eq "status isn't evaluated" "$(nf $VS:shop/storefront .status) $(row $VS:shop/storefront status)" "na (status not evaluated)"
cat > "$TEST_TMP/part.yaml" <<'YAML'
apiVersion: gateway.solo.io/v1
kind: RouteTable
metadata: {name: alone, namespace: a, labels: {x: "1"}}
spec:
  routes:
    - {}
    - {delegateAction: {}}
    - {delegateAction: {ref: {name: no-namespace}}}
    - {delegateAction: {selector: {labels: {x: "1"}, expressions: [{key: x, operator: Exists}]}}}
    - {routeAction: {single: {upstream: {name: u}}}}
YAML
render INPUT="$TEST_TMP/part.yaml"
assert_eq "exit 0" "$OUT_RC" 0
assert_integrity "part"
assert_eq "a ref without a namespace finds nothing" "$(from $RT:a/alone delegates)" "(no namespace)/no-namespace"
assert_contains "labels with expressions is invalid" "$(row $RT:a/alone routes)" "can't be combined"
cat > "$TEST_TMP/shared.yaml" <<'YAML'
{apiVersion: gloo.solo.io/v1, kind: Upstream, metadata: {name: only, namespace: a}, spec: {static: {hosts: []}}}
---
{apiVersion: ratelimit.solo.io/v1alpha1, kind: RateLimitConfig, metadata: {name: rl, namespace: a}}
YAML
render INPUT="$TEST_TMP/shared.yaml"
assert_eq "Upstreams and shared kinds alone aren't Gloo Edge" "$(q '.products["gloo-edge"] // false')" false
graph_test_done
