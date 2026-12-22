#!/usr/bin/env bash
# An allowlisted client reaches the backend. Polls first, because new extauth replicas deny
# allowed requests for a few seconds after an AuthConfig lands. Asserts the backend's canary
# string, not only the status code, and the access-log line for the request.
set -euo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
. "$here/helpers/lib.sh"
fail=0

wait_code 200 60 203.0.113.7 /app/warmup || { echo "  ✗ /app never allowed 203.0.113.7 in 60s"; exit 1; }

check() {  # check <xff> <path>
  local id out code
  id="$(new_id)"; out="$(req "$id" "$1" "$2")"; code="$(echo "$out" | tail -1 | awk '{print $1}')"
  echo "  $1 → $2  $code"
  [ "$code" = 200 ] && echo "$out" | grep -q kgwopa-canary-ok || { echo "  ✗ want 200 with the canary"; fail=1; }
}
check 203.0.113.7   /app/anything
check 198.51.100.10 /app/anything
check 192.0.2.50    /public/anything

id="$(new_id)"; req "$id" 203.0.113.7 /app/logged >/dev/null
line="$(log_line "$id")" || { echo "  ✗ no access log line for $id"; exit 1; }
echo "  access log: response_code_details=$(field "$line" response_code_details) x_forwarded_for=$(field "$line" x_forwarded_for)"
[ "$(field "$line" response_code_details)" = via_upstream ] || { echo "  ✗ want via_upstream"; fail=1; }

[ "$fail" = 0 ] && echo "  ✓ allowlisted clients reach the backend"
exit "$fail"
