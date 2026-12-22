#!/usr/bin/env bash
# A client outside the allowlist gets 403 from the policy: response_code_details is
# ext_authz_denied and the denial is fast. Compare tests/30, where the 403 is a timeout.
set -euo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
. "$here/helpers/lib.sh"
fail=0

before="$(authz_count denied)"
id="$(new_id)"
read -r code secs <<<"$(req "$id" 192.0.2.50 /app/anything | tail -1)"
echo "  192.0.2.50 → /app/anything  $code in ${secs}s"
[ "$code" = 403 ] || { echo "  ✗ want 403"; fail=1; }

line="$(log_line "$id")" || { echo "  ✗ no access log line for $id"; exit 1; }
det="$(field "$line" response_code_details)"; flags="$(field "$line" response_flags)"
echo "  access log: response_code_details=$det response_flags=$flags"
[ "$det" = ext_authz_denied ] || { echo "  ✗ want ext_authz_denied"; fail=1; }
after="$(authz_count denied)"
echo "  ext_authz.denied: $before → $after"
[ "$after" -gt "$before" ] || { echo "  ✗ ext_authz.denied did not increase"; fail=1; }

[ "$fail" = 0 ] && echo "  ✓ the policy denies a client outside the allowlist (ext_authz_denied)"
exit "$fail"
