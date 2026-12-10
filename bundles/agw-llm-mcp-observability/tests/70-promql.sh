#!/usr/bin/env bash
# Every starter query in docs/*.md, run VERBATIM against Prometheus. The queries are read out of
# the ```promql blocks at run time, so an edit to a cheatsheet is tested by the next run. A query
# passes when Prometheus accepts it and returns at least one series -- a misspelled metric or
# label returns an empty vector, which is exactly the class of error this catches.
#
# Optional: self-skips without the monitoring add-on
# (solomog monitoring CLUSTER=<c>, or add `monitoring` to the stack chain).
set -uo pipefail
. "$(dirname "$0")/../helpers/lib-obs.sh"
obs_require_env
DOCS="$(cd "$(dirname "$0")/../docs" && pwd)"
Q="${TMPDIR:-/tmp}/obs-queries.$$"
trap 'rm -f "$Q" "$OBS_BODY"; [ -n "${pf:-}" ] && kill "$pf" 2>/dev/null' EXIT

# prometheus-operated is the operator-managed service in front of the Prometheus pods (9090). Do
# not match on "prometheus" alone: kube-prometheus-stack's Grafana service is also named
# *-prometheus and listens on 3000.
svc=$(obs_k get svc -n monitoring -o name 2>/dev/null | grep -E '/prometheus-operated$' | head -1)
[ -n "$svc" ] || svc=$(obs_k get svc -n monitoring -o name 2>/dev/null | grep -E 'kube-pr-prometheus$|kube-prometheus-prometheus$' | head -1)
if [ -z "$svc" ]; then
  echo "   - SKIP: no Prometheus in namespace monitoring. Install it with: solomog monitoring CLUSTER=${CLUSTER:-<c>}"
  exit 0
fi

# One query per "# comment" in each promql block; continuation lines are joined. The MCP route
# placeholder is filled in with this bundle's route.
awk '
  /^```promql/ { inb = 1; next }
  /^```/ && inb { if (q != "") print q; q = ""; inb = 0; next }
  inb && /^#/ { if (q != "") print q; q = ""; next }
  inb && NF { sub(/^ +/, ""); q = (q == "" ? $0 : q " " $0) }
' "$DOCS"/llm-observability.md "$DOCS"/mcp-observability.md \
  | sed 's#<namespace>/<route>#agentgateway-system/obs-mcp#' > "$Q"
n=$(wc -l < "$Q" | tr -d ' ')
echo "== ${n} starter queries from the cheatsheets =="
[ "$n" -ge 9 ] || { echo "✗ expected at least 9 queries in docs/*.md, found ${n}"; exit 1; }

port=$(( 20000 + RANDOM % 20000 ))
obs_k port-forward -n monitoring "$svc" "${port}:9090" >/dev/null 2>&1 &
pf=$!
sleep 3

# rate() needs two samples inside the window with the counter moving between them, and the
# scrape interval is 30s: send traffic, wait a scrape, repeat, until every query has a series.
pending=$(seq 1 "$n")
for round in 1 2 3 4 5 6 7 8; do
  obs_llm_traffic >/dev/null 2>&1
  obs_mcp_traffic >/dev/null 2>&1
  OBS_FAIL=0
  sleep 20
  still=""
  for i in $pending; do
    query=$(sed -n "${i}p" "$Q")
    res=$(curl -s "http://127.0.0.1:${port}/api/v1/query" --data-urlencode "query=${query}")
    case "$res" in
      *'"status":"error"'*) still="$still $i" ;;
      *'"result":[]'*)      still="$still $i" ;;
      *'"result":[{'*)      ;;
      *)                    still="$still $i" ;;
    esac
  done
  pending="$still"
  [ -z "$pending" ] && break
  echo "     round ${round}: $(echo $pending | wc -w | tr -d ' ') queries still empty, waiting for another scrape"
done

for i in $(seq 1 "$n"); do
  query=$(sed -n "${i}p" "$Q")
  case " $pending " in
    *" $i "*)
      res=$(curl -s "http://127.0.0.1:${port}/api/v1/query" --data-urlencode "query=${query}" | head -c 300)
      bad "no series: ${query}"
      echo "       Prometheus said: ${res}" ;;
    *) ok "${query}" ;;
  esac
done

obs_finish promql
