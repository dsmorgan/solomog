#!/usr/bin/env bash
# PeerAuthentication refuses plaintext. AuthorizationPolicy lets the client read catalog, not write.
set -euo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"; . "$here/helpers/lib.sh"
rc=0; k -n istiodemo-partner exec deploy/client -- curl -s -m 5 -o /dev/null http://web.istiodemo-shop/hostname >/dev/null 2>&1 || rc=$?
check "plaintext to a STRICT namespace is reset (curl exit 56)" "$rc" 56
check "client may GET catalog" "$(code shop http://catalog/get)" 200
check "client may not POST to catalog" "$(code shop -X POST http://catalog/post)" 403
check "the policy covers catalog only: POST to web works" "$(code shop -X POST http://web/post)" 200
