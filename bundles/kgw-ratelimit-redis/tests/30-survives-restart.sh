#!/usr/bin/env bash
# Counters outlive the rate limiter: use up a fresh key's 5 requests, restart both rate-limiter
# replicas, and the next request for that key is still 429. With in-memory counters it would be
# 200. Waits for a fresh minute first so the restart fits inside one window.
set -euo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
. "$here/helpers/lib.sh"

wait_fresh_window 55
key="$(new_key)"
codes="$(codes_of "$key" 5)"
echo "  client $key: $codes"
[ "$codes" = "200 200 200 200 200" ] || { echo "  ✗ want 5 × 200 before the restart"; exit 1; }

sel="app.kubernetes.io/instance=$RL_DEPLOY"
before="$(k -n "$EXT_NS" get pods -l "$sel" -o name | sort | tr '\n' ' ')"
k -n "$EXT_NS" rollout restart "deploy/$RL_DEPLOY" >/dev/null
k -n "$EXT_NS" rollout status "deploy/$RL_DEPLOY" --timeout=90s >/dev/null
# shellcheck disable=SC2086
k -n "$EXT_NS" wait --for=delete $before --timeout=45s >/dev/null 2>&1 || true
after="$(k -n "$EXT_NS" get pods -l "$sel" -o name | sort | tr '\n' ' ')"
echo "  rate-limiter pods before: ${before:-?}"
echo "  rate-limiter pods after:  ${after:-?}"
for p in $before; do
  case " $after " in *" $p "*) echo "  ✗ old pod $p is still there; the restart didn't finish"; exit 1 ;; esac
done

left="$(seconds_left_in_minute)"
c="$(code_of "$key")"
echo "  after the restart (${left}s left in the window): $c"
if [ "$c" = 429 ]; then
  echo "  ✓ the count survived a restart of every rate-limiter replica"
  exit 0
fi
if [ "$left" -ge 58 ]; then
  echo "  ✗ inconclusive: the restart ran into the next one-minute window. Re-run the test."
else
  echo "  ✗ want 429: the count didn't survive the restart, so it wasn't in Redis"
fi
exit 1
