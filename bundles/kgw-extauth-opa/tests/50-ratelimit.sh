#!/usr/bin/env bash
# Global rate limiting: 5 requests a minute per X-Kgwopa-Client value on /limited, then 429.
# Each attempt uses a fresh client key, so a rerun inside the minute starts from zero. The first
# attempt after apply can pass everything while the rate limiter loads its config, so the test
# retries with a new key for up to 60s before it fails.
set -euo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
. "$here/helpers/lib.sh"

deadline=$(( $(date +%s) + 60 ))
while :; do
  key="$(new_id)"; codes=""
  for i in 1 2 3 4 5 6 7; do
    codes="$codes $(code_of "$(new_id)" 192.0.2.50 /limited -H "X-Kgwopa-Client: $key")"
  done
  codes="${codes# }"
  echo "  client $key: $codes"
  [ "$codes" = "200 200 200 200 200 429 429" ] && break
  if [ "$(date +%s)" -ge "$deadline" ]; then
    echo "  ✗ want 5 × 200 then 429. All 200s: the limit isn't enforced; check the rate-limiter-$CLASS"
    echo "    logs in $EXT_NS and that RateLimitConfig kgwopa-limited is ACCEPTED. Rate limiting"
    echo "    fails open, so a limiter that's down also shows as all 200s."
    exit 1
  fi
  sleep 5
done

codes=""
for i in 1 2 3 4 5 6 7; do codes="$codes $(code_of "$(new_id)" 192.0.2.50 /limited)"; done
echo "  no client header:$codes"
case "$codes" in *429*) echo "  ✗ requests without the header were limited"; exit 1 ;; esac

echo "  ✓ 5 a minute per client, then 429; requests without the key aren't counted"
