#!/usr/bin/env bash
# The Gateway API Gateway of class istio routes to the same Service.
set -euo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"; . "$here/helpers/lib.sh"
check "HTTPRoute reaches catalog" "$(from partner -H 'Host: api.istiodemo.test' http://api-istio.istiodemo-gw/hostname | grep -c 'catalog-v')" 1
check "a path with no rule is a 404" "$(code partner -H 'Host: api.istiodemo.test' http://api-istio.istiodemo-gw/get)" 404
