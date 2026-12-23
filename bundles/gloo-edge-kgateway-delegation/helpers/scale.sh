#!/usr/bin/env bash
# Cost of N tenants delegating to one shared child, and of changing that child.
#
#   CONTEXT=vcluster-docker_<cluster> bash helpers/scale.sh <edge|flat|tree> [tenants=515] [changes=3]
#
#   edge  N VirtualServices → one RouteTable (10 routes)
#   flat  N parent HTTPRoutes → one child HTTPRoute (10 rules)
#   tree  the same through middle routes of at most 32 parents each
#
# Runs in its own namespace and deletes it at the end. Prints: seconds until the last tenant is
# served after creation, seconds for each shared-child change to reach the last tenant, controller
# CPU per change (all replicas), controller anonymous memory, and the proxy's route config size.
# Run one layout at a time: both controllers share the node. CPU and memory need vind.
set -euo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"; . "$here/helpers/lib.sh"
d="$here"; while [ ! -f "$d/scripts/lib/load.sh" ]; do d="$(dirname "$d")"; [ "$d" = / ] && { echo "scripts/lib/load.sh not found" >&2; exit 1; }; done
. "$d/scripts/lib/load.sh"
layout="${1:?edge, flat or tree}"; N="${2:-515}"; CHANGES="${3:-3}"
case "$layout" in edge|flat|tree) ;; *) echo "want edge, flat or tree" >&2; exit 2 ;; esac
[ "$N" -le 1024 ] || { echo "at most 1024 tenants (32 middle routes x 32 parents)" >&2; exit 2; }
ns="dlg-scale-$layout"; work="$(mktemp -d)"
trap 'rm -rf "$work"; k delete ns "$ns" --wait=false >/dev/null 2>&1 || true' EXIT
now() { python3 -c 'import time; print("%.1f" % time.time())'; }
since() { python3 -c 'import sys; print("%.1f" % (float(sys.argv[2]) - float(sys.argv[1])))' "$1" "$2"; }
to() { echo "{group: delegation.kgateway.dev, kind: label, name: $1, namespace: $ns}"; }

shared() {  # <version>: the shared child; every route stamps the version
  local i
  if [ "$layout" = edge ]; then
    printf 'apiVersion: gateway.solo.io/v1\nkind: RouteTable\nmetadata: {name: shared, namespace: %s, labels: {dlg/table: scale}}\nspec:\n  routes:\n' "$ns"
    for i in 0 1 2 3 4 5 6 7 8 9; do
      echo "    - {matchers: [{prefix: /anything/s/$i}], routeAction: {single: {upstream: {name: backend, namespace: dlg-shared}}}, options: {headerManipulation: {requestHeadersToAdd: [{header: {key: X-Dlg-Route, value: $1}}]}}}"
    done
  else
    printf 'apiVersion: gateway.networking.k8s.io/v1\nkind: HTTPRoute\nmetadata: {name: shared, namespace: %s, labels: {delegation.kgateway.dev/label: shared}}\nspec:\n  rules:\n' "$ns"
    for i in 0 1 2 3 4 5 6 7 8 9; do
      echo "    - {matches: [{path: {type: PathPrefix, value: /anything/s/$i}}], filters: [{type: RequestHeaderModifier, requestHeaderModifier: {set: [{name: X-Dlg-Route, value: $1}]}}], backendRefs: [{name: backend, namespace: dlg-shared, port: 80}]}"
    done
  fi
}
tenant() {  # <i>
  local ref=shared
  echo "---"
  if [ "$layout" = edge ]; then
    cat <<YAML
apiVersion: gateway.solo.io/v1
kind: VirtualService
metadata: {name: s$1, namespace: $ns}
spec: {virtualHost: {domains: [s$1.$layout.dlg.test], routes: [{matchers: [{prefix: /anything/s}], delegateAction: {selector: {labels: {dlg/table: scale}, namespaces: ["*"]}}}]}}
YAML
  else
    [ "$layout" = tree ] && ref="mid$(( ($1 - 1) / 32 ))"
    cat <<YAML
apiVersion: gateway.networking.k8s.io/v1
kind: HTTPRoute
metadata: {name: s$1, namespace: $ns}
spec: {parentRefs: [{name: scale}], hostnames: [s$1.$layout.dlg.test], rules: [{matches: [{path: {type: PathPrefix, value: /anything/s}}], backendRefs: [$(to $ref)]}]}
YAML
  fi
}
if [ "$layout" = edge ]; then
  url=http://gateway-proxy.gloo-system.svc; cns=gloo-system; csel=gloo=gloo; cctr=gloo; pns=gloo-system; psel=gloo=gateway-proxy; pctr=gateway-proxy
else
  url="http://scale.$ns.svc:8080"; cns=kgateway-system; csel=app.kubernetes.io/name=enterprise-kgateway; cctr=controller; pns="$ns"; psel=gateway.networking.k8s.io/gateway-name=scale; pctr=kgateway-proxy
fi
wait_served() {  # <version> <timeout s>: poll the last tenant from inside the cluster, every 0.2 s
  k -n dlg-client exec deploy/client -- sh -c 'i=0; while [ $i -lt '$(( $2 * 5 ))' ]; do
    curl -s -m 5 -H "Host: s'"$N.$layout"'.dlg.test" "'"$url"'/anything/s/9" | grep -q "\"'"$1"'\"" && exit 0; i=$((i+1)); sleep 0.2; done; exit 1'
}
anon_mb() {  # largest controller replica's anonymous memory
  local p cid
  for p in $(k -n "$cns" get pods -l "$csel" --field-selector=status.phase=Running -o name); do
    cid="$(k -n "$cns" get "$p" -o json | jq -r --arg c "$cctr" '.status.containerStatuses[]|select(.name==$c)|.containerID|split("//")[1]')"
    docker exec "vcluster.cp.${CONTEXT#vcluster-docker_}" sh -c "cat \$(find /sys/fs/cgroup/kubepods.slice -type d -name '*$cid*' | head -1)/memory.stat" 2>/dev/null | awk '$1=="anon"{printf "%d\n", $2/1048576}'
  done | sort -n | tail -1
}
cpu() { cgroup_cpu_sum "$CONTEXT" "$cns" "$csel" "$cctr" usage_usec; }

mem0="$(anon_mb)"
k create ns "$ns" >/dev/null
if [ "$layout" != edge ]; then
  k apply -f - >/dev/null <<YAML
apiVersion: gateway.networking.k8s.io/v1beta1
kind: ReferenceGrant
metadata: {name: $ns, namespace: dlg-shared, labels: {$BUNDLE_LABEL}}
spec: {from: [{group: gateway.networking.k8s.io, kind: HTTPRoute, namespace: $ns}], to: [{group: "", kind: Service, name: backend}]}
---
apiVersion: gateway.networking.k8s.io/v1
kind: Gateway
metadata: {name: scale, namespace: $ns}
spec: {gatewayClassName: enterprise-kgateway, listeners: [{name: http, protocol: HTTP, port: 8080}]}
YAML
  trap 'rm -rf "$work"; k delete ns "$ns" --wait=false >/dev/null 2>&1 || true; k -n dlg-shared delete referencegrant "$ns" --ignore-not-found >/dev/null 2>&1 || true' EXIT
  k -n "$ns" wait gateway.gateway.networking.k8s.io/scale --for=condition=Programmed --timeout=60s >/dev/null
fi
shared v0 | k apply -f - >/dev/null
if [ "$layout" = tree ]; then
  for m in $(seq 0 $(( (N - 1) / 32 ))); do cat <<YAML
---
apiVersion: gateway.networking.k8s.io/v1
kind: HTTPRoute
metadata: {name: mid$m, namespace: $ns, labels: {delegation.kgateway.dev/label: mid$m}}
spec: {rules: [{matches: [{path: {type: PathPrefix, value: /anything/s}}], backendRefs: [$(to shared)]}]}
YAML
  done | k create -f - >/dev/null
fi
# Four creators in parallel; the last tenant goes last.
for c in 0 1 2 3; do for i in $(seq 1 $((N - 1))); do [ $((i % 4)) = $c ] && tenant "$i"; done > "$work/$c.yaml" || true; done
t0="$(now)"
pids=""; for c in 0 1 2 3; do k create -f "$work/$c.yaml" >/dev/null & pids="$pids $!"; done
for p in $pids; do wait "$p"; done
tenant "$N" | k create -f - >/dev/null
t1="$(now)"
wait_served v0 120 || { echo "last tenant not served within 120 s" >&2; exit 1; }
echo "layout=$layout tenants=$N  created in $(since "$t0" "$t1")s, last tenant served $(since "$t1" "$(now)")s later"
sleep 8
c0="$(cpu)"
for v in $(seq 1 "$CHANGES"); do
  shared "v$v" > "$work/s.yaml"; k apply -f "$work/s.yaml" >/dev/null; t="$(now)"
  wait_served "v$v" 60 || { echo "change $v not served within 60 s" >&2; exit 1; }
  echo "  change $v reached the last tenant in $(since "$t" "$(now)")s"
  sleep 3
done
c1="$(cpu)"
echo "  controller CPU per change: $(( (c1 - c0) / CHANGES / 1000 )) ms (all replicas, idle work included); anonymous memory ${mem0} → $(anon_mb) MiB (largest replica)"
pod="$(load_pods "$CONTEXT" "$pns" "$psel" | head -1)"
envoy_admin "$CONTEXT" "$pns" "$pod" "$pctr" "config_dump?resource=dynamic_route_configs" > "$work/rc.json"
jq -r --arg d ".$layout.dlg.test" '[.configs[].route_config.virtual_hosts[]?|select(any(.domains[]; contains($d)))] | "  proxy route config: \(length) virtual hosts, \([.[].routes|length]|add) routes, \((tostring|length)/1024|floor) KiB"' "$work/rc.json"
if [ "$layout" != edge ]; then
  echo "  shared child status: $(k -n "$ns" get httproutes.gateway.networking.k8s.io shared -o json | jq -r '"\(.status.parents|length) parents listed, generation \(.metadata.generation), observed \([.status.parents[]?.conditions[].observedGeneration]|unique|join(","))"')"
fi
