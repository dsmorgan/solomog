#!/usr/bin/env bash
# Everything is up, every route and policy is accepted, and each variant answers.
set -euo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"; . "$here/helpers/lib.sh"
k -n sls wait deploy --all --for=condition=Available --timeout=90s >/dev/null
k -n sls wait gateway.gateway.networking.k8s.io/sls --for=condition=Programmed --timeout=60s >/dev/null
out="$(k -n sls get httproutes.gateway.networking.k8s.io,enterprisekgatewaytrafficpolicies.enterprisekgateway.solo.io,backendconfigpolicies.gateway.kgateway.dev -o json | jq -r '.items[]
  | [(.status.parents//.status.ancestors//[])[].conditions[]] as $c
  | "\(if ($c|length)>0 and all($c[]; .status=="True") then "✓" else "✗" end) \(.kind) \(.metadata.name)"')"
echo "$out" | sed 's/^/  /'
if echo "$out" | grep -q '✗'; then exit 1; fi
client 'for v in "$@"; do set -- $(req "$v"); [ "$1" = 200 ] || { echo "  ✗ $v answered $1"; exit 1; }; done' $SLIDING hash-generated persist-permanent
echo "  ✓ every variant answers 200"
