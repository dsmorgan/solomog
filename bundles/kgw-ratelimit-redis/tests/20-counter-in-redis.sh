#!/usr/bin/env bash
# The counter lives in the external Redis: after 3 requests for a fresh key, Redis holds that
# key with value 3 and a TTL of at most 60s. Then the reverse: set a fresh key's counter to 5
# directly in Redis, and the first request through the Gateway is already a 429. That proves the
# rate limiter reads this Redis, not a cache of its own.
set -euo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
. "$here/helpers/lib.sh"
fail=0

wait_fresh_window 20
key="$(new_key)"
codes="$(codes_of "$key" 3)"
rk="$(redis_key "$key")"
val="$(redis get "$rk" | tr -d '\r')"; ttl="$(redis ttl "$rk" | tr -d '\r')"
echo "  3 requests ($codes) → Redis $rk = ${val:-<none>}, ttl ${ttl:-?}s"
if [ "$val" = 3 ] && [ "${ttl:-0}" -gt 0 ] && [ "${ttl:-99}" -le 60 ]; then :; else
  fail=1
  echo "  ✗ want value 3 and a TTL in 1–60. Keys in Redis now:"
  redis --scan --pattern "*$key*" | sed 's/^/    /'
fi

wait_fresh_window 20
key="$(new_key)"; rk="$(redis_key "$key")"
redis set "$rk" 5 EX 60 >/dev/null
c="$(code_of "$key")"
echo "  counter set to 5 in Redis, first request: $c"
[ "$c" = 429 ] || { fail=1; echo "  ✗ want 429: the rate limiter didn't read the value written to Redis"; }

[ "$fail" = 0 ] && echo "  ✓ the rate limiter's counters are in the external Redis, both ways"
exit "$fail"
