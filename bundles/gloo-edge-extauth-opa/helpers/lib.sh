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

# solomog's shared load and Envoy helpers (scripts/lib/load.sh). Tests get SOLOMOG_LIB from
# solomog; run by hand, walk up from this file to the repo's scripts/lib.
if [ -z "${SOLOMOG_LIB:-}" ]; then
  _d="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
  while [ "$_d" != "/" ] && [ ! -f "$_d/scripts/lib/load.sh" ]; do _d="$(dirname "$_d")"; done
  SOLOMOG_LIB="$_d/scripts/lib"
fi
# shellcheck source=/dev/null
. "$SOLOMOG_LIB/load.sh"
PROXY_SEL="gloo=gateway-proxy"

new_id() { echo "edgeopa-$(date +%s)-$RANDOM"; }

# req <id> <x-forwarded-for> <path>
#   prints the body, then a last line "<http_code> <seconds>"
req() {
  k -n "$APP_NS" exec deploy/edgeopa-client -- curl -s -m 10 \
    -H "Host: $VHOST" -H "X-Edgeopa-Test: $1" -H "X-Forwarded-For: $2" \
    -w '\n%{http_code} %{time_total}\n' "$GW_URL$3"
}

proxy_pods() { load_pods "$CONTEXT" "$GLOO_NS" "$PROXY_SEL"; }

# authz_count <ok|denied|error> — summed over every gateway-proxy pod.
# Uses the per-upstream counter (cluster.<upstream>.ext_authz.*). Envoy also keeps the same
# numbers under http.<listener>.ext_authz.*; summing both would double-count.
authz_count() {
  envoy_stat_sum "$CONTEXT" "$GLOO_NS" "$PROXY_SEL" gateway-proxy "^cluster\..*\.ext_authz\.$1\$"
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
