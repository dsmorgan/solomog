#!/usr/bin/env bash
# Hermetic tests for the shared parts of `solomog graph`: ownership, merging, ghosts, unused
# detection, and the page. They use a stub product, so no real product model is involved.
set -euo pipefail
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib/graph/test/render.sh"
export GRAPH_PRODUCTS="$FIX/stub"
R=httproute

echo "==> ownership and merging"
render INPUT="$FIX/mixed-stub.yaml"
assert_eq "exit 0" "$OUT_RC" 0
assert_integrity "mixed"
assert_eq "both products present" "$(q '.products|[.agentgateway,.stub]|tojson')" '[true,true]'
assert_eq "same Gateway name, two owners" "$(nf gateway:stub/gw .product)/$(nf gateway:agw/gw .product)" "stub/agentgateway"
assert_eq "unknown controller isn't drawn" "$(nf gateway:stub/other .id)" absent
assert_contains "unknown controller is reported" "$OUT_LOG" "stub/other"
assert_contains "its route is reported" "$OUT_LOG" "stub/foreign-only"
assert_eq "route on both Gateways is one shared node" "$(nf $R:apps/both '.products|tojson')" '["agentgateway","stub"]'
assert_eq "route on both keeps both parents" "$(en $R:apps/both gateway:stub/gw parentRef)$(en $R:apps/both gateway:agw/gw parentRef)" 11
assert_eq "delegated child belongs to its parent's product" "$(nf $R:apps/child .product)" stub
assert_eq "shared Service is one node" "$(nf backend:service:apps/shared '.products|tojson')" '["agentgateway","stub"]'
assert_eq "shared edge isn't doubled" "$(en $R:apps/both backend:service:apps/shared backendRef)" 1
assert_eq "missing Service is a ghost" "$(nf backend:service:apps/gone '[.ghost,.kind]|tojson')" '[true,"Service"]'
assert_contains "subtitle names the product" "$(cat "$OUT_HTML")" "stub (test) 1.0"
assert_contains "product YAML is embedded" "$(cat "$OUT_HTML")" "stub.example.test/v1"

if [ -x "$CHROME" ]; then
  echo "==> page"
  page_state "$OUT_HTML" "" true > "$TEST_TMP/all" & page_state "$OUT_HTML" stub false > "$TEST_TMP/stub" & wait
  assert_eq "no script error" "$(jq -r '.error' "$TEST_TMP/all")" null
  assert_eq "a view per product" "$(jq -r '.views|gsub("\n";" ")' "$TEST_TMP/all")" "view agentgateway stub all"
  assert_contains "only the unattached widget is unused" "$(jq -c '.unused' "$TEST_TMP/all")" '"widgets.stub.example.test:apps/loose"'
  assert_not_contains "attached widget is used" "$(jq -c '.unused' "$TEST_TMP/all")" "apps/attached"
  assert_eq "stub view hides agentgateway" "$(jq '[.nodes[]|select(.id=="gateway:agw/gw")]|length' "$TEST_TMP/stub")" 0
  assert_eq "stub view keeps shared nodes" "$(jq '[.nodes[]|select(.id=="backend:service:apps/shared")]|length' "$TEST_TMP/stub")" 1
  assert_eq "missing target of unused config shows with it" "$(jq '[.nodes[]|select(.id=="httproute:apps/nowhere")]|length' "$TEST_TMP/all")" 1
  assert_eq "and is hidden with it" "$(jq '[.nodes[]|select(.id=="httproute:apps/nowhere")]|length' "$TEST_TMP/stub")" 0
  assert_eq "registry sets the shape" "$(jq -r '.nodes[]|select(.id|test("attached"))|.shape' "$TEST_TMP/stub")" diamond
else echo "  SKIP  page checks (Chrome not found)"; fi

echo "==> a product alone"
awk 'BEGIN{RS="---\n";ORS="---\n"} !/namespace: agw/' "$FIX/mixed-stub.yaml" > "$TEST_TMP/alone.yaml"
render INPUT="$TEST_TMP/alone.yaml"
assert_eq "alone exit 0" "$OUT_RC" 0
assert_eq "no agentgateway side" "$(q '[.elements[].data|select(.product=="agentgateway")]|length')" 0
assert_integrity "alone"
graph_test_done
