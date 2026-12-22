#!/usr/bin/env bash
# Shared functions for tests and helpers. Source it; needs CONTEXT (solomog sets it for tests;
# by hand: CONTEXT=vcluster-docker_<cluster>).
#
# Requests go from the kgwrl-client pod to the Gateway's Service. The rate-limit key is the
# X-Kgwrl-Client header; each test uses fresh key values so a rerun inside the minute starts at 0.

: "${CONTEXT:?set CONTEXT (solomog sets it for tests)}"
APP_NS=kgwrl
EXT_NS=kgateway-system
CLASS=kgwrl
RL_DEPLOY="rate-limiter-$CLASS"
GW_URL="http://kgwrl.kgwrl.svc:8080"
VHOST=kgwrl.test

k() { kubectl --context "$CONTEXT" "$@"; }

# solomog's shared Envoy helpers (scripts/lib/load.sh). Tests get SOLOMOG_LIB from solomog; run
# by hand, walk up from this file to the repo's scripts/lib.
if [ -z "${SOLOMOG_LIB:-}" ]; then
  _d="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
  while [ "$_d" != "/" ] && [ ! -f "$_d/scripts/lib/load.sh" ]; do _d="$(dirname "$_d")"; done
  SOLOMOG_LIB="$_d/scripts/lib"
fi
# shellcheck source=/dev/null
. "$SOLOMOG_LIB/load.sh"
PROXY_SEL="gateway.networking.k8s.io/gateway-name=kgwrl"
PROXY_CTR=kgateway-proxy

# rl_count <ok|over_limit|error|failure_mode_allowed> — Envoy's rate-limit counter, summed over
# every proxy pod.
rl_count() { envoy_stat_sum "$CONTEXT" "$APP_NS" "$PROXY_SEL" "$PROXY_CTR" "^cluster\..*\.ratelimit\.$1\$"; }

new_key() { echo "kgwrl-$(date +%s)-$RANDOM"; }

# code_of <client-key> — one request through the Gateway; prints the HTTP code.
code_of() {
  k -n "$APP_NS" exec deploy/kgwrl-client -- curl -s -m 10 -o /dev/null -w '%{http_code}' \
    -H "Host: $VHOST" -H "X-Kgwrl-Client: $1" "$GW_URL/"
}

# codes_of <client-key> <n> — n requests, the codes space-separated.
codes_of() {
  local out="" i=0
  while [ "$i" -lt "$2" ]; do out="$out $(code_of "$1")"; i=$((i + 1)); done
  echo "${out# }"
}

# redis <args...> — redis-cli inside the Redis pod, over TLS with the password.
redis() {
  # shellcheck disable=SC2016
  k -n "$APP_NS" exec deploy/kgwrl-redis -- sh -c \
    'redis-cli --tls --cacert /tls/ca.crt -a "$REDIS_PASSWORD" --no-auth-warning "$@"' redis "$@"
}

# redis_key <client-key> — the counter key for this client in the current one-minute window.
# The rate limiter's layout: tree|solo.io|generic_key^<ns>.<RateLimitConfig>|<descriptor>^<value>|<window start>
redis_key() {
  local now; now="$(date +%s)"
  echo "tree|solo.io|generic_key^$APP_NS.kgwrl|kgwrl-client^$1|$(( now - now % 60 ))"
}

# seconds_left_in_minute — the window is aligned to the wall-clock minute.
seconds_left_in_minute() { echo $(( 60 - $(date +%s) % 60 )); }

# wait_fresh_window <need_s> — if fewer than need_s seconds are left in this minute, wait for the
# next one, so a multi-step check doesn't straddle two windows.
wait_fresh_window() {
  local left; left="$(seconds_left_in_minute)"
  if [ "$left" -lt "$1" ]; then echo "  waiting ${left}s for a fresh one-minute window"; sleep "$((left + 1))"; fi
}

# wait_enforced <timeout_s> — poll with fresh keys until a key gets 5 × 200 then 429.
wait_enforced() {
  local deadline=$(( $(date +%s) + $1 )) key codes
  while [ "$(date +%s)" -lt "$deadline" ]; do
    wait_fresh_window 15
    key="$(new_key)"; codes="$(codes_of "$key" 6)"
    [ "$codes" = "200 200 200 200 200 429" ] && return 0
    sleep 3
  done
  echo "  last codes: ${codes:-none}" >&2
  return 1
}

# proxy_pods — the kgwrl Gateway's proxy pod names.
proxy_pods() {
  k -n "$APP_NS" get pods -l gateway.networking.k8s.io/gateway-name=kgwrl \
    --field-selector=status.phase=Running -o jsonpath='{range .items[*]}{.metadata.name}{"\n"}{end}'
}
