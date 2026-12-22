#!/usr/bin/env bash
# With Redis down, rate limiting fails open: a key past its limit gets 200s, not 429s or 5xx.
# Envoy's counters say why: ratelimit.error and ratelimit.failure_mode_allowed each move by one
# a request. Scales Redis to 0 and restores it on exit, then waits until the limit is enforced again.
# Redis here keeps nothing on disk, so the restore also starts every counter from 0.
set -euo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
. "$here/helpers/lib.sh"

restore() {
  k -n "$APP_NS" scale deploy/kgwrl-redis --replicas=1 >/dev/null
  k -n "$APP_NS" rollout status deploy/kgwrl-redis --timeout=120s >/dev/null || true
}
trap restore EXIT

k -n "$APP_NS" scale deploy/kgwrl-redis --replicas=0 >/dev/null
k -n "$APP_NS" wait --for=delete pod -l app=kgwrl-redis --timeout=60s >/dev/null 2>&1 || true
err0="$(rl_count error)"; fma0="$(rl_count failure_mode_allowed)"
key="$(new_key)"
codes="$(codes_of "$key" 7)"
echo "  Redis down, client $key: $codes"
derr=$(( $(rl_count error) - err0 )); dfma=$(( $(rl_count failure_mode_allowed) - fma0 ))
echo "  Envoy ratelimit.error +$derr, ratelimit.failure_mode_allowed +$dfma"
fail=0
[ "$codes" = "200 200 200 200 200 200 200" ] || { fail=1; echo "  ✗ want 7 × 200 (fail open)"; }
[ "$derr" = 7 ] && [ "$dfma" = 7 ] || { fail=1; echo "  ✗ want both counters +7: each request should be an error the proxy let through"; }

restore; trap - EXIT
if wait_enforced 90; then
  echo "  limit enforced again after Redis came back"
else
  fail=1; echo "  ✗ the limit didn't come back within 90s of Redis returning"
fi
[ "$fail" = 0 ] && echo "  ✓ Redis down fails open; the limit returns with Redis"
exit "$fail"
