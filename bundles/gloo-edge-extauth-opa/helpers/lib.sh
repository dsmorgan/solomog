#!/usr/bin/env bash
# Shared functions for tests and helpers. Source it; needs CONTEXT (solomog sets it for tests;
# by hand: CONTEXT=vcluster-docker_<cluster>).
#
# Requests go from the edgeopa-client pod to the gateway-proxy Service, with X-Forwarded-For set
# by the caller the way a cloud load balancer would set it. Every request carries an
# X-Edgeopa-Test id, which the access log records as test_id, so a test can find its own line.

: "${CONTEXT:?set CONTEXT (solomog sets it for tests)}"
GLOO_NS=gloo-system
APP_NS=edgeopa
GW_URL="http://gateway-proxy.gloo-system.svc:80"
VHOST=edgeopa.test

k() { kubectl --context "$CONTEXT" "$@"; }

new_id() { echo "edgeopa-$(date +%s)-$RANDOM"; }

# req <id> <x-forwarded-for> <path>
#   prints the body, then a last line "<http_code> <seconds>"
req() {
  k -n "$APP_NS" exec deploy/edgeopa-client -- curl -s -m 10 \
    -H "Host: $VHOST" -H "X-Edgeopa-Test: $1" -H "X-Forwarded-For: $2" \
    -w '\n%{http_code} %{time_total}\n' "$GW_URL$3"
}

proxy_pods() {
  k -n "$GLOO_NS" get pod -l gloo=gateway-proxy --field-selector=status.phase=Running \
    -o jsonpath='{range .items[*]}{.metadata.name}{"\n"}{end}'
}

# authz_count <ok|denied|error> — summed over every gateway-proxy pod.
# Uses the per-upstream counter (cluster.<upstream>.ext_authz.*). Envoy also keeps the same
# numbers under http.<listener>.ext_authz.*; summing both would double-count.
authz_count() {
  local p total=0 n
  for p in $(proxy_pods); do
    n="$(k -n "$GLOO_NS" exec "$p" -c gateway-proxy -- \
          wget -qO- "http://127.0.0.1:19000/stats?filter=^cluster\..*\.ext_authz\.$1\$" 2>/dev/null \
          | awk -F': ' '{s+=$2} END {print s+0}')"
    total=$((total + ${n:-0}))
  done
  echo "$total"
}

# log_line <id> [timeout_s] — the access log line for one request, polling because Envoy
# flushes its access log a few seconds after the request.
log_line() {
  local id="$1" deadline=$(( $(date +%s) + ${2:-20} )) p line
  while [ "$(date +%s)" -lt "$deadline" ]; do
    for p in $(proxy_pods); do
      line="$(k -n "$GLOO_NS" logs "$p" -c gateway-proxy --since=10m 2>/dev/null | grep "\"test_id\":\"$id\"" | tail -1)"
      [ -n "$line" ] && { echo "$line"; return 0; }
    done
    sleep 2
  done
  return 1
}

# field <json> <key> — one top-level string or number from a flat JSON log line.
field() { echo "$1" | jq -r --arg k "$2" '.[$k] // empty'; }
