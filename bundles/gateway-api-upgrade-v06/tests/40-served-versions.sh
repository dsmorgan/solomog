#!/usr/bin/env bash
# What clients can still use. HTTPRoute is served at v1 and v1beta1, not v1alpha2: anything that
# still writes v1alpha2 HTTPRoutes (an operator, a converter, a GitOps repo) fails after the
# upgrade with "the server doesn't have a resource type". The test passes when that holds; it is
# the client-side change to plan for.
set -euo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
. "$here/helpers/lib.sh"
fail=0
for v in v1 v1beta1 v1alpha2; do
  if k get --raw "/apis/$GROUP/$v" 2>/dev/null | jq -e '.resources[] | select(.name=="httproutes")' >/dev/null; then s=served; else s="not served"; fi
  echo "  HTTPRoute $v: $s"
  case "$v:$s" in v1:served|v1beta1:served|"v1alpha2:not served") ;; *) fail=1 ;; esac
done
[ "$fail" = 0 ] && echo "  ✓ v1 and v1beta1 served; v1alpha2 HTTPRoute clients must move before the upgrade"
exit "$fail"
