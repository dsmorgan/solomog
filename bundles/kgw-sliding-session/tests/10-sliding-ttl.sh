#!/usr/bin/env bash
# Sliding TTL of 6 s, with curl's cookie jar playing the browser: a request every 4 s for 12 s keeps
# one cookie and one pod, past two TTLs. After 8 idle seconds the cookie is gone and a new session starts.
set -euo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"; . "$here/helpers/lib.sh"
client '
one() {
  v="$1"; j="$(mktemp)"; pods=""; n=0
  first="$(req "$v" -b "$j" -c "$j")"
  set -- $(req "$v" -b "$j" -c "$j"); pod="$2"; id="$3"; ok=1
  for t in 4 8 12; do sleep 4; set -- $(req "$v" -b "$j" -c "$j"); [ "$2 $3 $4" = "$pod $id 6" ] || { ok=0; echo "  ✗ $v at ${t}s: $* (want $pod $id 6)"; }; done
  sleep 8; sent="$(curl -s -b "$j" -H "Host: $v.sls.test" http://sls.sls.svc:8080/headers | grep -c "$id" || true)"
  # hash modes mint a new ID; persistence modes send the first cookie again, without a Max-Age
  [ "$sent" = 0 ] || { ok=0; echo "  ✗ $v: the cookie outlived 8 idle seconds"; }
  [ "$ok" = 1 ] && echo "  ✓ $v: same pod and cookie for 12 s of use, dropped after 8 s idle"
  [ "$ok" = 1 ]
}
pids=""; for v in "$@"; do one "$v" & pids="$pids $!"; done; rc=0; for p in $pids; do wait "$p" || rc=1; done; exit $rc' $SLIDING
