#!/usr/bin/env bash
# 60 sessions per variant while the app scales from 4 to 6 pods, then loses a pod. Hashing moves
# part of the sessions on every scale event; sessionPersistence moves only those on the lost pod,
# and the renewer must not send the old cookie after Envoy's new one.
set -euo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"; . "$here/helpers/lib.sh"
VARS="hash-transform persist-transform persist-extproc"; N=60
trap 'k -n sls scale deploy/app --replicas=4 >/dev/null; k -n sls rollout status deploy/app --timeout=60s >/dev/null' EXIT
client 'for v in "$@"; do : > /tmp/t40.$v; for i in $(seq 1 '$N'); do set -- $(req $v); echo "$2 $3" >> /tmp/t40.$v; done; done' $VARS
check() {  # [gone pod]: "<variant> <moved> <of those, on the gone pod> <errors> <double Set-Cookie>"
  client 'gone="$1"; shift; for v in "$@"; do m=0 g=0 e=0 d=0; while read -r pod id; do
    set -- $(req $v -H "Cookie: $(name $v)=$id" </dev/null)
    [ "$1" = 200 ] || e=$((e+1)); [ "$5" -le 1 ] || d=$((d+1))
    [ "$2" = "$pod" ] || { m=$((m+1)); [ "$pod" = "$gone" ] && { g=$((g+1)); case "$v" in persist*) [ "$3" != "$id" ] && [ "$3" != - ] || e=$((e+1)) ;; esac; }; }
    done < /tmp/t40.$v; echo "$v $m $g $e $d"; done' "${1:-none}" $VARS
}
fail=0
k -n sls scale deploy/app --replicas=6 >/dev/null; k -n sls rollout status deploy/app --timeout=90s >/dev/null; sleep 3
echo "  scale 4 → 6, sessions moved of $N:"
while read -r v m g e d; do echo "    $v: $m"
  case "$v" in hash*) [ "$m" -gt 0 ] ;; *) [ "$m" = 0 ] ;; esac && [ "$e$d" = 00 ] || { fail=1; echo "    ✗ errors=$e double=$d"; }; done <<EOF
$(check)
EOF
gone="$(k -n sls exec deploy/client -- sh -c 'cat /tmp/t40.persist-*' | awk '{print $1}' | sort | uniq -c | sort -rn | awk 'NR==1{print $2}')"
k -n sls delete pod "$gone" --wait=true >/dev/null; k -n sls rollout status deploy/app --timeout=90s >/dev/null; sleep 3
echo "  pod $gone deleted, sessions moved (of those, on that pod):"
while read -r v m g e d; do echo "    $v: $m ($g)"
  case "$v" in persist*) [ "$m" = "$g" ] && [ "$g" -gt 0 ] ;; esac && [ "$e$d" = 00 ] || { fail=1; echo "    ✗ errors=$e double=$d"; }; done <<EOF
$(check "$gone")
EOF
[ "$fail" = 0 ] && echo "  ✓ persistence moves only the lost pod's sessions, once, with one new cookie; hashing moves others too"
exit "$fail"
