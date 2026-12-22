#!/usr/bin/env bash
# The limit: a fresh X-Kgwrl-Client value gets 5 × 200, then 429. Requests without the header
# aren't counted. Retries for up to 60s while a new rate limiter loads its config.
set -euo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
. "$here/helpers/lib.sh"

if ! wait_enforced 60; then
  echo "  ✗ want 5 × 200 then 429. All 200s: the limit isn't enforced. Rate limiting fails open,"
  echo "    so a limiter that can't reach Redis also shows as all 200s: check $RL_DEPLOY logs in $EXT_NS."
  exit 1
fi
key="$(new_key)"; codes="$(codes_of "$key" 7)"
echo "  client $key: $codes"
[ "$codes" = "200 200 200 200 200 429 429" ] || { echo "  ✗ want 5 × 200 then 2 × 429"; exit 1; }

codes="$(k -n "$APP_NS" exec deploy/kgwrl-client -- sh -c \
  "for i in 1 2 3 4 5 6 7; do curl -s -o /dev/null -w '%{http_code} ' -H 'Host: $VHOST' $GW_URL/; done")"
echo "  no client header: $codes"
case "$codes" in *429*) echo "  ✗ requests without the header were limited"; exit 1 ;; esac
echo "  ✓ 5 a minute per client, then 429"
