#!/usr/bin/env bash
# Shared by tests/ and helpers/. Needs CONTEXT (solomog test sets it; by hand:
# CONTEXT=vcluster-docker_<cluster>). bash 3.2-safe.
: "${CONTEXT:?set CONTEXT, for example CONTEXT=vcluster-docker_geopa}"
k() { kubectl --context "$CONTEXT" "$@"; }

EDGE_URL="http://gateway-proxy.gloo-system.svc:80"
KGW_URL="http://sbs.sbs-gw.svc:8080"
LABEL="solomog.io/bundle=gloo-edge-kgateway-side-by-side"

# call <edge|kgw> <tenant> → "<http code> <X-Sbs-Gateway or -> <caller SPIFFE URI or ->"
# Sent from the curl pod outside the mesh, the way a load balancer reaches either gateway.
# The backend echoes its request headers: X-Sbs-Gateway says which gateway routed it, and the
# X-Forwarded-Client-Cert its sidecar adds names the mesh identity that called it.
call() {
  local url out code body
  case "$1" in edge) url="$EDGE_URL" ;; kgw) url="$KGW_URL" ;; *) echo "call: edge or kgw" >&2; return 2 ;; esac
  out="$(k -n sbs-client exec deploy/client -- curl -s -m 5 -H "Host: $2.sbs.test" \
           -w '\n%{http_code}' "$url/headers" 2>/dev/null || true)"
  code="$(printf '%s\n' "$out" | tail -n 1)"
  body="$(printf '%s\n' "$out" | sed '$d')"
  local fields
  fields="$(printf '%s' "$body" | jq -r '
      (.headers["X-Sbs-Gateway"][0] // "-") + " " +
      ((.headers["X-Forwarded-Client-Cert"][0] // "") | (capture("URI=(?<u>[^;,]*)").u // "-"))' 2>/dev/null || true)"
  # A 404 or 503 has no JSON body: report "- -" so callers can match on three fields.
  printf '%s %s\n' "${code:-000}" "${fields:-- -}"
}

# managers <kind> <ns> <name> → "manager/subresource,…" (sorted, unique)
managers() {
  k -n "$2" get "$1" "$3" --show-managed-fields -o json |
    jq -r '[.metadata.managedFields[] | "\(.manager)/\(.subresource // "main")"] | unique | join(",")'
}
