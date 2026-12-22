#!/usr/bin/env bash
# When extauth can't answer within the ext_authz timeout (Settings.extauth.requestTimeout,
# 200ms by default), Envoy itself answers 403. The policy never said no.
#
# /slow is allowed for everyone, but its rule burns CPU on purpose. So a 403 here can only be
# the timeout: response_code_details=ext_authz_error and a duration at the timeout. Both 403
# kinds carry the same response flag (UAEX), so response_flags alone can't tell them apart.
set -euo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
. "$here/helpers/lib.sh"
fail=0

timeout="$(k -n "$GLOO_NS" get settings default -o jsonpath='{.spec.extauth.requestTimeout}')"
echo "  ext_authz timeout: ${timeout:-<unset, 200ms>}"

before="$(authz_count error)"
id="$(new_id)"
read -r code secs <<<"$(req "$id" 203.0.113.7 /slow | tail -1)"
echo "  GET /slow  →  $code in ${secs}s"
if [ "$code" = 200 ]; then
  echo "  ✗ /slow was answered in time. Widen the ranges in slow_work (30-opa-policy.yaml) or"
  echo "    lower EDGEOPA_EXTAUTH_TIMEOUT, then re-apply."
  exit 1
fi
[ "$code" = 403 ] || { echo "  ✗ want 403"; fail=1; }

line="$(log_line "$id")" || { echo "  ✗ no access log line for $id"; exit 1; }
det="$(field "$line" response_code_details)"; flags="$(field "$line" response_flags)"; dur="$(field "$line" duration)"
echo "  access log: response_code_details=$det response_flags=$flags duration=${dur}ms"
[ "$det" = ext_authz_error ] || { echo "  ✗ want ext_authz_error"; fail=1; }
after="$(authz_count error)"
echo "  ext_authz.error: $before → $after"
[ "$after" -gt "$before" ] || { echo "  ✗ ext_authz.error did not increase"; fail=1; }

[ "$fail" = 0 ] && echo "  ✓ a slow extauth turns into a 403 (ext_authz_error), not a policy denial"
exit "$fail"
