#!/usr/bin/env bash
# An allowlisted source IP on /app reaches the backend: OPA said yes and Envoy forwarded.
# Asserts the backend's canary string, not just the status code.
set -euo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
. "$here/helpers/lib.sh"

before="$(authz_count ok)"
id="$(new_id)"
out="$(req "$id" 203.0.113.7 /app/anything)"
read -r code secs <<<"$(echo "$out" | tail -1)"
echo "  GET /app/anything  X-Forwarded-For: 203.0.113.7  →  $code in ${secs}s"

fail=0
[ "$code" = 200 ] || { echo "  ✗ want 200. A 403 here means the policy or the XFF parsing changed; see tests/20 for how to read it"; fail=1; }
echo "$out" | grep -q edgeopa-canary-ok || { echo "  ✗ backend canary missing from the body"; fail=1; }

line="$(log_line "$id")" || { echo "  ✗ no access log line for $id"; exit 1; }
echo "  access log: response_code_details=$(field "$line" response_code_details)"
after="$(authz_count ok)"
echo "  ext_authz.ok: $before → $after"
[ "$after" -gt "$before" ] || { echo "  ✗ ext_authz.ok did not increase"; fail=1; }

[ "$fail" = 0 ] && echo "  ✓ allowed"
exit "$fail"
