#!/usr/bin/env bash
# Every Gateway API CRD stores only its storage version, so nothing remains in etcd at a
# version a later release may drop. ReferenceGrant is the one v0.6 stored at v1alpha2.
set -euo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
. "$here/helpers/lib.sh"
fail=0
for c in $(gw_crds); do
  stored="$(k get crd "$c" -o jsonpath='{.status.storedVersions[*]}')"
  storage="$(k get crd "$c" -o jsonpath='{.spec.versions[?(@.storage==true)].name}')"
  printf '  %-45s stored [%s] storage %s\n' "$c" "$stored" "$storage"
  [ "$stored" = "$storage" ] || fail=1
done
[ "$fail" = 0 ] && echo "  ✓ every CRD stores only its storage version" \
  || echo "  ✗ rerun the bundle's apply: helpers/upgrade-gateway-api.sh step 5 trims storedVersions"
exit "$fail"
