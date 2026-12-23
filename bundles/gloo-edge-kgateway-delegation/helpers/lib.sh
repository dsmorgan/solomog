#!/usr/bin/env bash
# Shared by tests/ and helpers/. Needs CONTEXT. bash 3.2-safe.
: "${CONTEXT:?set CONTEXT, for example CONTEXT=vcluster-docker_geopa}"
k() { kubectl --context "$CONTEXT" "$@"; }
BUNDLE_LABEL="solomog.io/bundle: gloo-edge-kgateway-delegation"

# probe <edge|kgw> <host prefix> <path>... → one line per path: "<path> <code> <route> <timeout ms>"
# One kubectl exec for all paths. "-" where the backend didn't answer.
probe() {
  local gw="$1" host="$2.dlg.test" url; shift 2
  case "$gw" in edge) url=http://gateway-proxy.gloo-system.svc ;; kgw) url=http://dlg.dlg-gw.svc:8080 ;; *) return 2 ;; esac
  k -n dlg-client exec deploy/client -- sh -c '
    url="$1"; host="$2"; shift 2
    for p in "$@"; do
      out="$(curl -s -m 5 -w " code=%{http_code}" -H "Host: $host" "$url$p" | tr -d "\n ")"
      r="$(echo "$out" | sed -n "s/.*\"X-Dlg-Route\":\[\"\([^\"]*\)\".*/\1/p")"
      t="$(echo "$out" | sed -n "s/.*\"X-Envoy-Expected-Rq-Timeout-Ms\":\[\"\([0-9]*\)\".*/\1/p")"
      echo "$p ${out##*code=} ${r:--} ${t:--}"
    done' sh "$url" "$host" "$@"
}
code() { probe "$1" "$2" "$3" | awk '{print $2}'; }

# wait_for <seconds> <want> <command...>: poll until the command prints want
wait_for() {
  local end=$(( $(date +%s) + $1 )) want="$2" got=""; shift 2
  while :; do
    got="$("$@" 2>/dev/null || true)"
    [ "$got" = "$want" ] && return 0
    [ "$(date +%s)" -ge "$end" ] && { echo "  timed out: got '$got', want '$want'" >&2; return 1; }
    sleep 1
  done
}
