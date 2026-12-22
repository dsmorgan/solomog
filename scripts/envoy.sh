#!/usr/bin/env bash
set -euo pipefail
#
# solomog envoy — a read-only look at the Envoy proxies on a cluster, through each proxy's admin
# API. Works for Gloo Edge (gateway-proxy), kgateway proxies, and Istio sidecars or gateways
# (istio-proxy). Changes nothing.
#
# The summary view answers "is this proxy healthy and is it starved": Envoy version, state and
# worker count; CPU request, limit and cgroup throttling for every container in the pod (an
# extauth sidecar included); downstream response classes; ext_authz outcomes; overflow counters;
# memory; listener and cluster counts. Counters are cumulative since the proxy started.
#
# Usage: envoy.sh <cluster>
# Env (all optional):
#   VIEW       summary (default) | stats | server_info | clusters | listeners | config_dump
#   FILTER     regex on stat names, for VIEW=stats (Envoy's own ?filter=)
#   NAMESPACE  limit discovery to one namespace (required with POD)
#   POD        one pod by name
#   SELECTOR   a label selector instead of auto-discovery
#   CONTAINER  the proxy container; default the first of gateway-proxy, kgateway-proxy, envoy,
#              istio-proxy in the pod
#   ENVOY_ADMIN_PORT  admin port; default 15000 for istio-proxy, 19000 otherwise
#
# Auto-discovery finds pods with a gateway-proxy, kgateway-proxy or envoy container. Istio
# sidecars are only shown when asked for with POD or SELECTOR, since every meshed pod has one.

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=scripts/lib/target.sh
. "$REPO_DIR/scripts/lib/target.sh"
# shellcheck source=scripts/lib/load.sh
. "$REPO_DIR/scripts/lib/load.sh"

CLUSTER="${1:-}"
solomog_require_cluster "$CLUSTER" envoy
CTX="$(solomog_context "$CLUSTER")"
VIEW="${VIEW:-summary}"
FILTER="${FILTER:-}"
NAMESPACE="${NAMESPACE:-}"
POD="${POD:-}"
SELECTOR="${SELECTOR:-}"
CONTAINER="${CONTAINER:-}"

case "$VIEW" in
  summary|stats|server_info|clusters|listeners|config_dump) ;;
  *) echo "Error: VIEW=$VIEW — use summary, stats, server_info, clusters, listeners or config_dump." >&2; exit 2 ;;
esac
if [ -n "$POD" ] && [ -z "$NAMESPACE" ]; then
  echo "Error: POD needs NAMESPACE." >&2; exit 2
fi

if [ -t 1 ] && [ -z "${NO_COLOR:-}" ]; then
  B=$'\033[1m'; D=$'\033[2m'; RED=$'\033[31m'; G=$'\033[32m'; R=$'\033[0m'
else
  B=''; D=''; RED=''; G=''; R=''
fi

if ! kubectl --context "$CTX" get ns >/dev/null 2>&1; then
  echo "Error: can't reach context '$CTX' (is cluster '$CLUSTER' up?)." >&2; exit 1
fi

# ── Targets: "namespace pod container" lines. ────────────────────────────────
PROXY_NAMES='["gateway-proxy","kgateway-proxy","envoy","istio-proxy"]'
targets() {
  local json
  if [ -n "$POD" ]; then
    json="$(kubectl --context "$CTX" -n "$NAMESPACE" get pod "$POD" -o json | jq '{items:[.]}')"
  elif [ -n "$SELECTOR" ]; then
    if [ -n "$NAMESPACE" ]; then
      json="$(kubectl --context "$CTX" -n "$NAMESPACE" get pod -l "$SELECTOR" -o json)"
    else
      json="$(kubectl --context "$CTX" get pod -A -l "$SELECTOR" -o json)"
    fi
  elif [ -n "$NAMESPACE" ]; then
    json="$(kubectl --context "$CTX" -n "$NAMESPACE" get pod -o json)"
  else
    json="$(kubectl --context "$CTX" get pod -A -o json)"
  fi
  # Explicit targets may pick istio-proxy; auto-discovery skips sidecars.
  local names="$PROXY_NAMES"
  [ -z "$POD$SELECTOR" ] && names='["gateway-proxy","kgateway-proxy","envoy"]'
  printf '%s' "$json" | LC_ALL=C tr -d '\000-\037' | jq -r --argjson names "$names" --arg want "$CONTAINER" '
    .items[] | select(.status.phase=="Running" and .metadata.deletionTimestamp == null)
    | . as $p
    | ([.spec.containers[].name] ) as $cs
    | (if $want != "" then (if ($cs | index($want)) then $want else empty end)
       else ([$names[] as $n | select($cs | index($n)) | $n] | .[0] // empty) end) as $c
    | "\($p.metadata.namespace) \($p.metadata.name) \($c)"'
}

TARGETS="$(targets)"
if [ -z "$TARGETS" ]; then
  echo "No Envoy proxy pods found on ${CTX}." >&2
  echo "  Auto-discovery looks for gateway-proxy, kgateway-proxy and envoy containers." >&2
  echo "  For a sidecar or another name: SELECTOR=app=foo, or NAMESPACE=ns POD=name [CONTAINER=istio-proxy]." >&2
  exit 1
fi

# ── Summary helpers. ─────────────────────────────────────────────────────────
# sum_stats <regex on name> — sum of matching counters in $STATS.
sum_stats() { printf '%s\n' "$STATS" | awk -F': ' -v re="$1" '$1 ~ re && $2 ~ /^[0-9]+$/ {s+=$2} END {print s+0}'; }
mib() { awk -v b="$1" 'BEGIN {printf "%.0fMiB", b/1048576}'; }

summary() {
  local ns="$1" pod="$2" ctr="$3"
  local info node ver state conc up
  node="$(kubectl --context "$CTX" -n "$ns" get pod "$pod" -o jsonpath='{.spec.nodeName}')"
  echo "${B}${ns}/${pod}${R}  ${D}[${ctr}] node ${node}${R}"

  if ! info="$(envoy_admin "$CTX" "$ns" "$pod" "$ctr" server_info 2>/dev/null)" || [ -z "$info" ]; then
    echo "  ${RED}admin API unreachable on port $(envoy_admin_port "$ctr")${R} (set ENVOY_ADMIN_PORT?)"
    return 0
  fi
  ver="$(printf '%s' "$info" | jq -r '.version // "?"' | awk -F/ '{print ($2 != "" ? $2 : $1)}')"
  state="$(printf '%s' "$info" | jq -r '.state // "?"')"
  conc="$(printf '%s' "$info" | jq -r '.command_line_options.concurrency // "?"')"
  up="$(printf '%s' "$info" | jq -r '.uptime_current_epoch // "?"')"
  printf '  %-14s %s  %s  workers %s  uptime %s\n' envoy "$ver" "$state" "$conc" "$up"

  # Resources and CPU throttling, per container: the sidecars share the pod's node with Envoy.
  local c res stat periods thr thr_us pct
  for c in $(kubectl --context "$CTX" -n "$ns" get pod "$pod" -o jsonpath='{range .spec.containers[*]}{.name}{"\n"}{end}'); do
    res="$(kubectl --context "$CTX" -n "$ns" get pod "$pod" -o json | jq -r --arg c "$c" '
      .spec.containers[] | select(.name==$c) | .resources as $r
      | "cpu \($r.requests.cpu // "-")/\($r.limits.cpu // "-")  mem \($r.requests.memory // "-")/\($r.limits.memory // "-")"')"
    stat="$(cgroup_cpu_stat "$CTX" "$ns" "$pod" "$c")"
    if [ -n "$stat" ]; then
      periods="$(printf '%s\n' "$stat" | awk '$1=="nr_periods" {print $2}')"
      thr="$(printf '%s\n' "$stat" | awk '$1=="nr_throttled" {print $2}')"
      thr_us="$(printf '%s\n' "$stat" | awk '$1=="throttled_usec" {print $2}')"
      if [ "${periods:-0}" -gt 0 ]; then
        pct="$(awk -v t="${thr:-0}" -v p="$periods" 'BEGIN {printf "%.1f", 100*t/p}')"
        printf '  %-14s %-32s throttled %s/%s periods (%s%%), %ss\n' "$c" "$res" "${thr:-0}" "$periods" "$pct" \
          "$(awk -v u="${thr_us:-0}" 'BEGIN {printf "%.1f", u/1e6}')"
      else
        printf '  %-14s %-32s no CPU limit, never throttled\n' "$c" "$res"
      fi
    else
      printf '  %-14s %-32s %s\n' "$c" "$res" "${D}cgroup cpu.stat not readable${R}"
    fi
  done

  STATS="$(envoy_admin "$CTX" "$ns" "$pod" "$ctr" stats 2>/dev/null || true)"
  # Downstream responses, all listeners except the admin one.
  printf '  %-14s total %s  2xx %s  4xx %s  5xx %s\n' requests \
    "$(sum_stats '^http\.[^.]+\.downstream_rq_total$')" \
    "$(sum_stats '^http\.[^.]+\.downstream_rq_2xx$')" \
    "$(sum_stats '^http\.[^.]+\.downstream_rq_4xx$')" \
    "$(sum_stats '^http\.[^.]+\.downstream_rq_5xx$')"
  local ok denied err
  ok="$(sum_stats '^cluster\..*\.ext_authz\.ok$')"
  denied="$(sum_stats '^cluster\..*\.ext_authz\.denied$')"
  err="$(sum_stats '^cluster\..*\.ext_authz\.error$')"
  if [ "$((ok + denied + err))" -gt 0 ]; then
    [ "$err" -gt 0 ] && err="${RED}${err}${R}"
    printf '  %-14s ok %s  denied %s  error %s  %s\n' ext_authz "$ok" "$denied" "$err" "${D}(error = extauth failed or timed out; Envoy answers 403)${R}"
  fi
  local cxo rqo
  cxo="$(sum_stats '^cluster\..*\.upstream_cx_overflow$')"
  rqo="$(sum_stats '^cluster\..*\.upstream_rq_pending_overflow$')"
  if [ "$((cxo + rqo))" -gt 0 ]; then
    printf '  %-14s %supstream_cx_overflow %s  upstream_rq_pending_overflow %s%s\n' overflow "$RED" "$cxo" "$rqo" "$R"
  else
    printf '  %-14s %snone%s\n' overflow "$G" "$R"
  fi
  printf '  %-14s allocated %s  heap %s\n' memory \
    "$(mib "$(sum_stats '^server\.memory_allocated$')")" "$(mib "$(sum_stats '^server\.memory_heap_size$')")"
  printf '  %-14s listeners %s  clusters %s\n' config \
    "$(sum_stats '^listener_manager\.total_listeners_active$')" "$(sum_stats '^cluster_manager\.active_clusters$')"
}

STATS=""
first=1
while read -r ns pod ctr; do
  [ -n "$pod" ] || continue
  [ "$first" = 1 ] || echo
  first=0
  case "$VIEW" in
    summary) summary "$ns" "$pod" "$ctr" ;;
    stats)
      echo "${B}${ns}/${pod}${R} ${D}[${ctr}]${R}"
      envoy_admin "$CTX" "$ns" "$pod" "$ctr" "stats${FILTER:+?filter=$FILTER}" ;;
    *)
      echo "${B}${ns}/${pod}${R} ${D}[${ctr}]${R}"
      envoy_admin "$CTX" "$ns" "$pod" "$ctr" "$VIEW" ;;
  esac
done <<EOF
$TARGETS
EOF
