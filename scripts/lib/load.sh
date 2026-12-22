#!/usr/bin/env bash
# Load, contention and Envoy-reading helpers for bundle helpers and tests, and for `solomog envoy`.
# Source it; every function takes the kube context explicitly, so nothing depends on globals.
#
#   . "$SOLOMOG_LIB/load.sh"          # from a hook or test
#   . "$(load_lib_dir)/load.sh"       # see the snippet in docs: helpers walk up to scripts/lib
#
# Envoy admin reads (envoy_admin) try, in order: wget or curl inside the container, Istio's
# pilot-agent, then a kubectl port-forward (for distroless images with no shell). The admin port
# is 15000 for an istio-proxy container and 19000 otherwise (Gloo Edge, kgateway); set
# ENVOY_ADMIN_PORT to override.
#
# bash 3.2-safe: no associative arrays, no ${x,,}.

LOAD_FORTIO_IMAGE="${LOAD_FORTIO_IMAGE:-fortio/fortio:1.69.5}"
LOAD_HOG_IMAGE="${LOAD_HOG_IMAGE:-busybox:1.37}"

# load_pods <ctx> <ns> <selector> — names of Running pods matching a label selector, leaving
# out pods being deleted. A terminating pod still reports phase Running for its grace period,
# and reading its logs or admin API right after a rollout can hang or miss data.
load_pods() {
  kubectl --context "$1" -n "$2" get pod -l "$3" --field-selector=status.phase=Running -o json \
    | jq -r '.items[] | select(.metadata.deletionTimestamp == null) | .metadata.name'
}

# envoy_admin_port <container> — the admin port for a proxy container.
envoy_admin_port() {
  if [ -n "${ENVOY_ADMIN_PORT:-}" ]; then echo "$ENVOY_ADMIN_PORT"; return; fi
  case "$1" in istio-proxy) echo 15000 ;; *) echo 19000 ;; esac
}

# envoy_admin <ctx> <ns> <pod> <container> <path> — GET an admin path (for example
# "stats?filter=^server\." or "server_info") and print the body. Returns 1 if every method fails.
envoy_admin() {
  local ctx="$1" ns="$2" pod="$3" ctr="$4" path="$5"
  local port url out
  port="$(envoy_admin_port "$ctr")"
  url="http://127.0.0.1:${port}/${path}"
  # Every read has a timeout, so a proxy that's shutting down can't stall a caller.
  if out="$(kubectl --context "$ctx" -n "$ns" exec "$pod" -c "$ctr" -- wget -T 10 -qO- "$url" 2>/dev/null)"; then
    printf '%s\n' "$out"; return 0
  fi
  if out="$(kubectl --context "$ctx" -n "$ns" exec "$pod" -c "$ctr" -- curl -fsS -m 10 "$url" 2>/dev/null)"; then
    printf '%s\n' "$out"; return 0
  fi
  if [ "$ctr" = "istio-proxy" ] &&
     out="$(kubectl --context "$ctx" -n "$ns" exec "$pod" -c "$ctr" -- pilot-agent request GET "$path" 2>/dev/null)"; then
    printf '%s\n' "$out"; return 0
  fi
  _envoy_admin_portforward "$ctx" "$ns" "$pod" "$port" "$path"
}

# Port-forward fallback: a random local port, one request, then stop the forward.
_envoy_admin_portforward() {
  local ctx="$1" ns="$2" pod="$3" port="$4" path="$5"
  local log pf_pid lport i rc=1
  log="$(mktemp)"
  kubectl --context "$ctx" -n "$ns" port-forward "pod/$pod" ":$port" >"$log" 2>&1 &
  pf_pid=$!
  for i in 1 2 3 4 5 6 7 8 9 10; do
    lport="$(sed -n 's/^Forwarding from 127\.0\.0\.1:\([0-9]*\) .*/\1/p' "$log" | head -1)"
    [ -n "$lport" ] && break
    sleep 0.5
  done
  if [ -n "$lport" ]; then
    curl -fsS -m 10 "http://127.0.0.1:${lport}/${path}" && rc=0
  fi
  kill "$pf_pid" 2>/dev/null || true
  wait "$pf_pid" 2>/dev/null || true
  rm -f "$log"
  return "$rc"
}

# envoy_stat_sum <ctx> <ns> <selector> <container> <stat-regex> — one Envoy stat (or a family,
# by regex on the stat name) summed over every matching pod. Prints 0 when nothing matches.
envoy_stat_sum() {
  local ctx="$1" ns="$2" sel="$3" ctr="$4" re="$5"
  local p total=0 n
  for p in $(load_pods "$ctx" "$ns" "$sel"); do
    n="$(envoy_admin "$ctx" "$ns" "$p" "$ctr" "stats?filter=${re}" 2>/dev/null \
          | awk -F': ' '$2 ~ /^[0-9]+$/ {s+=$2} END {print s+0}')"
    total=$((total + ${n:-0}))
  done
  echo "$total"
}

# cgroup_cpu_stat <ctx> <ns> <pod> <container> — the container's cgroup v2 cpu.stat, one
# "key value" per line (usage_usec, nr_periods, nr_throttled, throttled_usec, ...). Empty when
# neither method works, or the node runs cgroup v1.
# First inside the container, with shell builtins only (the kgateway proxy image has `sh` but no
# `cat`). A distroless image (kgateway's ext-auth-service) has no shell; on a vind cluster the
# node is a Docker container, so read the container's cgroup from there instead.
cgroup_cpu_stat() {
  local ctx="$1" ns="$2" pod="$3" ctr="$4" out
  if out="$(kubectl --context "$ctx" -n "$ns" exec "$pod" -c "$ctr" --               sh -c 'while read -r l; do echo "$l"; done < /sys/fs/cgroup/cpu.stat' 2>/dev/null)" &&
     [ -n "$out" ]; then
    printf '%s\n' "$out"; return 0
  fi
  _cgroup_cpu_stat_vind "$ctx" "$ns" "$pod" "$ctr" || true
}

# vind only: docker exec into the node container (vcluster.cp.<cluster>, single-node vind) and
# read the cgroup by container ID. Silent and empty anywhere else.
_cgroup_cpu_stat_vind() {
  local ctx="$1" ns="$2" pod="$3" ctr="$4" cluster node cid
  case "$ctx" in vcluster-docker_*) cluster="${ctx#vcluster-docker_}" ;; *) return 1 ;; esac
  command -v docker >/dev/null 2>&1 || return 1
  node="vcluster.cp.$cluster"
  docker inspect "$node" >/dev/null 2>&1 || return 1
  cid="$(kubectl --context "$ctx" -n "$ns" get pod "$pod" -o json 2>/dev/null \
          | jq -r --arg c "$ctr" '.status.containerStatuses[]? | select(.name==$c) | .containerID // empty')"
  cid="${cid#*://}"
  [ -n "$cid" ] || return 1
  docker exec "$node" sh -c "d=\$(find /sys/fs/cgroup/kubepods.slice -type d -name '*$cid*' 2>/dev/null | head -1);
    [ -n \"\$d\" ] && cat \"\$d/cpu.stat\"" 2>/dev/null
}

# cgroup_cpu_sum <ctx> <ns> <selector> <container> <cpu.stat key> — one counter summed over pods.
cgroup_cpu_sum() {
  local ctx="$1" ns="$2" sel="$3" ctr="$4" key="$5"
  local p total=0 n
  for p in $(load_pods "$ctx" "$ns" "$sel"); do
    n="$(cgroup_cpu_stat "$ctx" "$ns" "$p" "$ctr" | awk -v k="$key" '$1==k {print $2}')"
    total=$((total + ${n:-0}))
  done
  echo "$total"
}

# load_hog_start <ctx> <ns> [cpu_request=12] [threads=32] — a Deployment `cpu-hog` of busy
# loops with a CPU request and no limit, standing in for busy pods that share the node. Under
# contention the kernel splits CPU by cgroup weight, which comes from the request: a container
# with no request gets the minimum weight, 1.
load_hog_start() {
  local ctx="$1" ns="$2" req="${3:-12}" threads="${4:-32}"
  kubectl --context "$ctx" apply -f - >/dev/null <<YAML
apiVersion: apps/v1
kind: Deployment
metadata:
  name: cpu-hog
  namespace: $ns
  labels: {app: cpu-hog}
spec:
  replicas: 1
  selector:
    matchLabels: {app: cpu-hog}
  template:
    metadata:
      labels: {app: cpu-hog}
    spec:
      terminationGracePeriodSeconds: 1
      containers:
        - name: hog
          image: $LOAD_HOG_IMAGE
          command: ["sh", "-c", "i=0; while [ \$i -lt $threads ]; do (while :; do :; done) & i=\$((i+1)); done; wait"]
          resources:
            requests: {cpu: "$req"}
YAML
  kubectl --context "$ctx" -n "$ns" rollout status deploy/cpu-hog --timeout=120s >/dev/null
  echo "cpu-hog running: request=$req threads=$threads"
}

# load_hog_stop <ctx> <ns>
load_hog_stop() {
  kubectl --context "$1" -n "$2" delete deploy/cpu-hog --ignore-not-found --wait=true >/dev/null
  kubectl --context "$1" -n "$2" wait --for=delete pod -l app=cpu-hog --timeout=60s >/dev/null 2>&1 || true
  echo "cpu-hog stopped"
}

# load_fortio_ensure <ctx> <ns> [cpu_request=1] — a `loadgen` Deployment running the fortio
# server (its CLI does the load runs through exec). Idempotent.
load_fortio_ensure() {
  local ctx="$1" ns="$2" req="${3:-1}"
  kubectl --context "$ctx" apply -f - >/dev/null <<YAML
apiVersion: apps/v1
kind: Deployment
metadata:
  name: loadgen
  namespace: $ns
  labels: {app: loadgen}
spec:
  replicas: 1
  selector:
    matchLabels: {app: loadgen}
  template:
    metadata:
      labels: {app: loadgen}
    spec:
      containers:
        - name: fortio
          image: $LOAD_FORTIO_IMAGE
          args: ["server", "-http-port", "8080"]
          resources:
            requests: {cpu: "$req"}
YAML
  kubectl --context "$ctx" -n "$ns" rollout status deploy/loadgen --timeout=120s >/dev/null
}

# load_fortio_run <ctx> <ns> <qps|0=max> <connections> <duration_s> <url> [header ...]
# Runs fortio from the loadgen pod. Prints one tab-separated line:
#   actual_qps  codes(200=n,403=m)  p50_ms  p90_ms  p99_ms  max_ms
load_fortio_run() {
  local ctx="$1" ns="$2" qps="$3" conns="$4" dur="$5" url="$6"
  shift 6
  local nh=$# h json
  # Rotate each header to the end of the positional list as "-H <header>", so values with
  # spaces survive without arrays of arrays.
  while [ "$nh" -gt 0 ]; do
    h="$1"; shift
    set -- "$@" -H "$h"
    nh=$((nh - 1))
  done
  # -allow-initial-errors: fortio otherwise aborts the run when a connection's first request
  # fails, and under contention that first request can already be an extauth-timeout 403.
  json="$(kubectl --context "$ctx" -n "$ns" exec deploy/loadgen -- fortio load -quiet \
            -allow-initial-errors -qps "$qps" -c "$conns" -t "${dur}s" -timeout 10s -json - \
            "$@" "$url" 2>/dev/null)"
  printf '%s' "$json" | jq -r '
    def pct(p): ((.DurationHistogram.Percentiles // []) | map(select(.Percentile==p)) | .[0].Value // 0) * 1000 | floor;
    [ (.ActualQPS // 0 | floor),
      ((.RetCodes // {}) | to_entries | map("\(.key)=\(.value)") | join(",")),
      pct(50), pct(90), pct(99), ((.DurationHistogram.Max // 0) * 1000 | floor) ] | @tsv'
}
