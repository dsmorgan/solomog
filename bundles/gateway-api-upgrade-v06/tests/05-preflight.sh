#!/usr/bin/env bash
# The control: every Gateway API CRD is at the target version and the legacy objects exist.
# Legacy objects missing means this cluster had Gateway API 1.x before the bundle ran, so the
# upgrade under test never happened here.
set -euo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
. "$here/helpers/lib.sh"
fail=0
for c in $(gw_crds); do
  b="$(k get crd "$c" -o jsonpath='{.metadata.annotations.gateway\.networking\.k8s\.io/bundle-version}')"
  [ "$b" = "$WANT" ] || { echo "  $c: $b (want $WANT)"; fail=1; }
done
echo "  $(gw_crds | wc -l | tr -d ' ') Gateway API CRDs; target $WANT"
n="$(k get httproutes.$GROUP -A -l solomog.io/bundle=gateway-api-upgrade-v06 -o name 2>/dev/null | wc -l | tr -d ' ')"
echo "  legacy HTTPRoutes: $n"
[ "$n" -ge 3 ] || { fail=1; echo "  ✗ no legacy objects: the cluster wasn't on v0.x when the bundle ran. Use a cluster"
                    echo "    without Gateway API, or CONTEXT=$CONTEXT bash helpers/reset.sh and apply again."; }
[ "$fail" = 0 ] && echo "  ✓ upgraded, legacy objects present"
exit "$fail"
