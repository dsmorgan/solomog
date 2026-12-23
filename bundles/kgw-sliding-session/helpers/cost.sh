#!/usr/bin/env bash
# What sliding renewal costs: the same load on a plain route, the template, and ExtProc.
#
#   CONTEXT=vcluster-docker_<cluster> bash helpers/cost.sh [qps=2000] [seconds=8] [rounds=2]
#
# Every request carries a session cookie, so each variant does its normal work: read it, renew it.
# Rounds run the variants in alternating order. Prints latency, proxy CPU per 1,000 requests, and
# ExtProc's own CPU and memory. Leaves the loadgen Deployment in the sls namespace.
set -euo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"; . "$here/helpers/lib.sh"
d="$here"; while [ ! -f "$d/scripts/lib/load.sh" ]; do d="$(dirname "$d")"; [ "$d" = / ] && { echo "scripts/lib/load.sh not found" >&2; exit 1; }; done
. "$d/scripts/lib/load.sh"
QPS="${1:-2000}"; SECS="${2:-8}"; ROUNDS="${3:-2}"
load_fortio_ensure "$CONTEXT" sls
gw=gateway.networking.k8s.io/gateway-name=sls
pcpu() { cgroup_cpu_sum "$CONTEXT" sls "$gw" kgateway-proxy usage_usec; }
ecpu() { cgroup_cpu_sum "$CONTEXT" sls app=extproc-hash extproc usage_usec; }
emem() {
  local p cid
  for p in $(k -n sls get pods -l app=extproc-hash -o name); do
    cid="$(k -n sls get "$p" -o jsonpath='{.status.containerStatuses[0].containerID}')"
    docker exec "vcluster.cp.${CONTEXT#vcluster-docker_}" sh -c "cat \$(find /sys/fs/cgroup/kubepods.slice -type d -name '*${cid#*//}*' | head -1)/memory.current" | awk '{printf "%.1f\n", $1/1048576}'
  done | sort -n | tail -1
}
id=0123456789abcdef0123456789abcdef
printf 'variant\tqps\tcodes\tp50\tp90\tp99\tmax (ms)\tproxy CPU ms/1k\tExtProc CPU ms/1k\n'
for r in $(seq 1 "$ROUNDS"); do
  order="hash-generated hash-transform hash-extproc"; [ $((r % 2)) = 0 ] && order="hash-extproc hash-transform hash-generated"
  for v in $order; do
    load_fortio_run "$CONTEXT" sls 200 4 2 http://sls.sls.svc:8080/status/200 "Host: $v.sls.test" "Cookie: sls-${v#hash-}=$id" >/dev/null
    p0="$(pcpu)"; e0="$(ecpu)"
    line="$(load_fortio_run "$CONTEXT" sls "$QPS" 16 "$SECS" http://sls.sls.svc:8080/status/200 "Host: $v.sls.test" "Cookie: sls-${v#hash-}=$id")"
    p1="$(pcpu)"; e1="$(ecpu)"; n=$((QPS * SECS))
    printf '%s\t%s\t%s\t%s\n' "$v" "$line" "$(( (p1 - p0) / n ))" "$(( (e1 - e0) / n ))"
  done
done
echo "ExtProc memory after load, largest replica: $(emem) MiB (cgroup memory.current)"
