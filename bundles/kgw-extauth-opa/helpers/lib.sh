#!/usr/bin/env bash
# Shared functions for tests and helpers. Source it; needs CONTEXT (solomog sets it for tests;
# by hand: CONTEXT=vcluster-docker_<cluster>).
#
# Requests go from the kgwopa-client pod to the Gateway's Service, with X-Forwarded-For set by
# the caller the way a cloud load balancer would set it. Every request carries an X-Kgwopa-Test
# id, which the access log records as test_id, so a test can find its own line.

: "${CONTEXT:?set CONTEXT (solomog sets it for tests)}"
APP_NS=kgwopa
EXT_NS=kgateway-system
CLASS=kgwopa
GW_URL="http://kgwopa.kgwopa.svc:8080"
VHOST=kgwopa.test
PROXY_CTR=kgateway-proxy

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
PROXY_SEL="gateway.networking.k8s.io/gateway-name=kgwopa"

new_id() { echo "kgwopa-$(date +%s)-$RANDOM"; }

# req <id> <x-forwarded-for> <path> [extra curl args...]
#   prints the body, then a last line "<http_code> <seconds>"
req() {
  local id="$1" xff="$2" path="$3"; shift 3
  k -n "$APP_NS" exec deploy/kgwopa-client -- curl -s -m 10 \
    -H "Host: $VHOST" -H "X-Kgwopa-Test: $id" -H "X-Forwarded-For: $xff" "$@" \
    -w '\n%{http_code} %{time_total}\n' "$GW_URL$path"
}

# code_of <id> <x-forwarded-for> <path> [extra curl args...] — the HTTP code alone.
code_of() { req "$@" | tail -1 | awk '{print $1}'; }

# wait_code <want> <timeout_s> <x-forwarded-for> <path> — poll until a request answers <want>.
# New extauth replicas deny allowed requests for a few seconds after an AuthConfig lands.
wait_code() {
  local want="$1" deadline=$(( $(date +%s) + $2 )) c=""
  while [ "$(date +%s)" -lt "$deadline" ]; do
    c="$(code_of "$(new_id)" "$3" "$4")"
    [ "$c" = "$want" ] && return 0
    sleep 2
  done
  echo "  last code: ${c:-none}" >&2
  return 1
}

proxy_pods() { load_pods "$CONTEXT" "$APP_NS" "$PROXY_SEL"; }

# authz_count <ok|denied|error> — summed over every proxy pod.
# Uses the per-cluster counter (cluster.<extauth cluster>.ext_authz.*). Envoy also keeps the same
# numbers under http.http.ext_authz.*; summing both would double-count.
authz_count() {
  envoy_stat_sum "$CONTEXT" "$APP_NS" "$PROXY_SEL" "$PROXY_CTR" "^cluster\..*\.ext_authz\.$1\$"
}

# log_line <id> [timeout_s] — the access log line for one request, polling because Envoy
# flushes its access log a few seconds after the request.
log_line() {
  local id="$1" deadline=$(( $(date +%s) + ${2:-20} )) p line
  while [ "$(date +%s)" -lt "$deadline" ]; do
    for p in $(proxy_pods); do
      line="$(k -n "$APP_NS" logs "$p" -c "$PROXY_CTR" --since=10m 2>/dev/null | grep "\"test_id\":\"$id\"" | tail -1)"
      [ -n "$line" ] && { echo "$line"; return 0; }
    done
    sleep 2
  done
  return 1
}

# field <json> <key> — one top-level string or number from a flat JSON log line.
field() { echo "$1" | jq -r --arg k "$2" '.[$k] // empty'; }
