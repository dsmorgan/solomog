#!/usr/bin/env bash
# The ServiceEntry host resolves only inside the mesh config. 192.0.2.1 is a placeholder address:
# the sidecar picks the destination from the host name.
set -euo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"; . "$here/helpers/lib.sh"
check "a sidecar reaches the outside host" "$(from shop --resolve rates.istiodemo.example:80:192.0.2.1 http://rates.istiodemo.example/hostname | grep -c 'rates-')" 1
