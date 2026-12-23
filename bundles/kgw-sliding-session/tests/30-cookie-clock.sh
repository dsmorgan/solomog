#!/usr/bin/env bash
# The expiry inside a Permanent cookie is the proxy node's uptime clock, not wall time (Envoy before
# 1.39; envoyproxy/envoy#44981). Proxies on nodes that booted at different times disagree about it.
# One node here, so hand-made cookies stand in for ones minted by a proxy on another node.
set -euo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"; . "$here/helpers/lib.sh"
py() { python3 - "$@" <<'P'
import base64, sys
a = sys.argv[1:]
if a[0] == "dec":
    b = base64.b64decode(a[1]); n = b[1]; e = s = 0
    for x in b[3+n:]: e |= (x & 127) << s; s += 7
    print(b[2:2+n].decode(), e)
else:
    e = int(a[2]); o = bytes([10, len(a[1])]) + a[1].encode() + b"\x10"
    while e > 127: o += bytes([e & 127 | 128]); e >>= 7
    print(base64.b64encode(o + bytes([e])).decode())
P
}
set -- $(client 'req persist-permanent'); set -- $(py dec "$3"); addr="$1"; exp="$2"; now="$(date +%s)"
echo "  cookie minted now: expires=$exp; Unix time is $now"
if [ "$exp" -gt $((now - 3600)) ]; then echo "  ✓ wall-clock expiry: this Envoy has the fix"; exit 0; fi
kept() { client 'n=0; for i in 1 2 3 4 5 6 7 8; do set -- "$1" $(req persist-permanent -H "Cookie: sls-permanent=$1"); [ "$4" = - ] && n=$((n+1)); done; echo $n' "$1"; }
old="$(kept "$(py enc "$addr" $((exp - 3600)))")"; new="$(kept "$(py enc "$addr" $((exp + 86400)))")"
echo "  fresh cookie from a node booted an hour later: honored $old/8 times"
echo "  cookie from a node booted a day earlier, a day past its 6 s TTL: honored $new/8 times"
[ "$old" = 0 ] && [ "$new" = 8 ] && echo "  ✓ expiry follows node uptime: don't rely on absoluteTimeout across nodes" || { echo "  ✗ want 0 and 8"; exit 1; }
