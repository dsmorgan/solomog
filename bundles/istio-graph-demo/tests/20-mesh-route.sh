#!/usr/bin/env bash
# The VirtualService with no gateway routes sidecar traffic: x-beta goes to v2, the rest to v1.
set -euo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"; . "$here/helpers/lib.sh"
for i in 1 2 3; do
  check "plain request $i goes to v1" "$(from shop http://catalog/hostname | grep -o 'catalog-v[12]')" catalog-v1
  check "x-beta request $i goes to v2" "$(from shop -H 'x-beta: true' http://catalog/hostname | grep -o 'catalog-v[12]')" catalog-v2
done
