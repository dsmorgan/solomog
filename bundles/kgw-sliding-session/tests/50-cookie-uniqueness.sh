#!/usr/bin/env bash
# 20 new clients arriving over one connection, as they do behind a load balancer that reuses
# connections. Envoy's generated hash cookie is the same for all of them, so they land on one pod.
# The minted cookies are all different.
set -euo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"; . "$here/helpers/lib.sh"
out="$(client 'for v in "$@"; do set -- "$v"; urls=""; for i in $(seq 1 20); do urls="$urls $U"; done
  curl -s -i -H "Host: $v.sls.test" $urls | tr -d "\r\"" > /tmp/t50
  echo "$v $(grep -i "^set-cookie: $(name $v)=" /tmp/t50 | sort -u | wc -l) $(grep "hostname:" /tmp/t50 | sort -u | wc -l)"; done' hash-generated hash-extproc hash-transform)"
echo "$out" | awk '{printf "  %s: %d distinct cookies, %d pods\n", $1, $2, $3}'
echo "$out" | awk '$1=="hash-generated"{a=($2==1&&$3==1)} $1!="hash-generated"{b+=($2==20&&$3>1)} END{exit !(a&&b==2)}' \
  && echo "  ✓ Envoy's own cookie repeats per connection; minted ones don't" || { echo "  ✗ want 1 cookie and 1 pod, then 20 cookies"; exit 1; }
