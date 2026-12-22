#!/usr/bin/env bash
# The ext_authz counters on the Envoy admin port (19000) account for every authorized request:
# one allow, one denial and one timeout move ok, denied and error by exactly one each.
# These are the counters to scrape in production to see timeouts without reading logs.
set -euo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
. "$here/helpers/lib.sh"
fail=0

o0="$(authz_count ok)"; d0="$(authz_count denied)"; e0="$(authz_count error)"
req "$(new_id)" 203.0.113.7 /app/anything >/dev/null
req "$(new_id)" 192.0.2.50  /app/anything >/dev/null
req "$(new_id)" 203.0.113.7 /slow         >/dev/null
o1="$(authz_count ok)"; d1="$(authz_count denied)"; e1="$(authz_count error)"

printf '  %-8s %6s → %-6s (want +1)\n' ok "$o0" "$o1" denied "$d0" "$d1" error "$e0" "$e1"
[ $((o1 - o0)) = 1 ] || { echo "  ✗ ok moved by $((o1 - o0))"; fail=1; }
[ $((d1 - d0)) = 1 ] || { echo "  ✗ denied moved by $((d1 - d0))"; fail=1; }
[ $((e1 - e0)) = 1 ] || { echo "  ✗ error moved by $((e1 - e0))"; fail=1; }
echo "  Names: cluster.<upstream>.ext_authz.{ok,denied,error}, also under http.http.ext_authz.*"
echo "  Read them: kubectl -n gloo-system exec deploy/gateway-proxy -c gateway-proxy -- \\"
echo "             wget -qO- 'http://127.0.0.1:19000/stats?filter=ext_authz'"

[ "$fail" = 0 ] && echo "  ✓ counters account for each outcome"
exit "$fail"
