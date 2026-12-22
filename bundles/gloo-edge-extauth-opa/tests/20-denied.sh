#!/usr/bin/env bash
# A source IP outside the /app allowlist gets a real policy denial: 403 with
# response_code_details=ext_authz_denied. The same IP on /public is allowed, which shows the
# 403 comes from the path-to-CIDR rule and not from a broken extauth.
set -euo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
. "$here/helpers/lib.sh"
fail=0

before="$(authz_count denied)"
id="$(new_id)"
read -r code secs <<<"$(req "$id" 192.0.2.50 /app/anything | tail -1)"
echo "  GET /app/anything  X-Forwarded-For: 192.0.2.50  →  $code in ${secs}s"
[ "$code" = 403 ] || { echo "  ✗ want 403"; fail=1; }

line="$(log_line "$id")" || { echo "  ✗ no access log line for $id"; exit 1; }
det="$(field "$line" response_code_details)"; flags="$(field "$line" response_flags)"
echo "  access log: response_code_details=$det response_flags=$flags"
[ "$det" = ext_authz_denied ] || { echo "  ✗ want ext_authz_denied (ext_authz_error means extauth failed, not the policy)"; fail=1; }
after="$(authz_count denied)"
echo "  ext_authz.denied: $before → $after"
[ "$after" -gt "$before" ] || { echo "  ✗ ext_authz.denied did not increase"; fail=1; }

id="$(new_id)"
read -r code secs <<<"$(req "$id" 192.0.2.50 /public/anything | tail -1)"
echo "  control: GET /public/anything  X-Forwarded-For: 192.0.2.50  →  $code"
[ "$code" = 200 ] || { echo "  ✗ /public should allow any IP; extauth may be failing every request"; fail=1; }

[ "$fail" = 0 ] && echo "  ✓ denied by policy"
exit "$fail"
