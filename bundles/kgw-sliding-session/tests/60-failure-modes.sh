#!/usr/bin/env bash
# Malformed cookies are answered at once on every variant. With ExtProc down (failOpen), requests
# still succeed and existing sessions keep their pod; only renewal stops.
set -euo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"; . "$here/helpers/lib.sh"
client 'rc=0; big="$(head -c 6000 /dev/zero | tr "\0" a)"
for v in "$@"; do n="$(name $v)"; bad=0
  for c in "$n=" "$n" "$n==;;;" ";;;=" "$n=%%%\"" "$n=$big" "$n=ChAx" "$n={{ x }}" "$n=a; $n=b" "$(printf "$n=\\377\\376")"; do
    r="$(curl -s -m 2 -o /dev/null -w "%{http_code}" -H "Host: $v.sls.test" -H "Cookie: $c" "$U")"; [ "$r" = 200 ] || { bad=1; echo "  ✗ $v: $r for $(echo "$c" | cut -c1-40)"; }; done
  [ $bad = 0 ] && echo "  ✓ $v: 10 malformed cookies, all 200" || rc=1; done; exit $rc' $SLIDING
trap 'k -n sls scale deploy/extproc-hash deploy/extproc-persist --replicas=2 >/dev/null; k -n sls rollout status deploy/extproc-hash --timeout=60s >/dev/null; k -n sls rollout status deploy/extproc-persist --timeout=60s >/dev/null' EXIT
client 'for v in hash-extproc persist-extproc; do set -- $(req $v); echo "$v $2 $3"; done > /tmp/t60'
k -n sls scale deploy/extproc-hash deploy/extproc-persist --replicas=0 >/dev/null
k -n sls wait --for=delete pod -l 'app in (extproc-hash,extproc-persist)' --timeout=60s >/dev/null; sleep 2
client 'rc=0; while read -r v pod id; do ok=0; for i in 1 2 3 4 5 6 7 8 9 10; do set -- $(req $v -H "Cookie: $(name $v)=$id" </dev/null); [ "$1 $2 $3" = "200 $pod -" ] && ok=$((ok+1)); done
  echo "  $v with ExtProc down: $ok/10 answered 200 by the same pod, not renewed"; [ $ok = 10 ] || rc=1; done < /tmp/t60; exit $rc'
echo "  ✓ fails open; sessions hold until their Max-Age runs out"
