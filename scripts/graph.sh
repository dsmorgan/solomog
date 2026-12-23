#!/usr/bin/env bash
set -euo pipefail
#
# graph.sh — `solomog graph`. Snapshots a cluster's agentgateway, kagent and Agent Substrate
# configuration and renders it as an interactive, self-contained HTML graph you explore in a
# browser:
#   agentgateway: Gateway (data plane) + control-plane deployment + pods → HTTPRoutes →
#                 Backends → Policies, with Gateway-API edges (parentRef / backendRef / targetRef).
#                 Also GRPCRoute, ListenerSet, EnterpriseListenerSet, ServiceEntry, AgentgatewayModel,
#                 GatewayClass parameters, AuthConfig / RateLimitConfig / WAFPolicy, and
#                 EnterpriseIdentityConfig (the identity Deployment reads the object named default;
#                 entConnector on a policy or backend points at it). Budget, role binding, RBAC
#                 policy, and external secret are drawn with no invented edges.
#   kagent:       controller → Agents → AgentTemplate / Harness (1.0) or declarative refs (0.10)
#                 → ModelConfigs / RemoteMCPServers; Harness → substrate WorkerPool → worker
#                 pods + SandboxConfig (model in lib/graph/kagent.jq)
#   others:       one registry + model pair per product in lib/graph/products/ (see its README)
# Any product may be absent. With more than one, the page has a view per product plus "all", and cross-product edges show which kagent model/MCP traffic
# rides an agentgateway route and which routes front kagent. Click any node for its details
# and a copy-paste `kubectl` command.
#
# The relationship model is the same one `routes` computes (kubectl + jq); this just emits
# it as Cytoscape.js elements, inlines them + the vendored graph lib into ONE HTML file
# (self-contained → works offline, shareable, could drop into an `export`), then serves it
# on an ephemeral local port and opens a browser tab. Optionally enriches with each gateway
# pod's admin /config_dump (version + which CRs the proxy actually loaded).
#
# INPUT= reads CRs from a file or a directory instead of a cluster (stacked YAML, JSON, or
# a JSON/YAML List). Status in those files is ignored unless STATUS=exported. Refs to objects
# that are not in the snapshot become ghost nodes (same kind, dashed) — on a cluster too.
#
# Usage: graph.sh <cluster>
# Env:
#   INPUT         file or directory of CRs. Omit to graph a cluster. Not with CLUSTER/CONTEXT.
#   STATUS        exported — on an INPUT render, color nodes from status in the files.
#   VERSION       version label on an INPUT render (the subtitle). Ignored for a cluster.
#   OPEN          true|false (default true) — open the generated HTML in a browser
#   SERVE         true (default false) — serve on a local port (Enter to stop) instead of just
#                 opening the self-contained file. localhost gives native clipboard copy.
#   FILTER        show only matching namespaces or solomog bundles, and what their traffic passes
#                 through. Comma-separated; each term matches part of a name. The page can change it.
#   VIEW          products to start with, comma-separated: agentgateway, kagent, kgateway, gloo-edge,
#                 istio (default all). The page can change it.
#   OUT           output HTML path (default .solomog/graph/<cluster>-<ts>.html)
#   PORT          serve port, SERVE=true only (default: an ephemeral free port)
#   DUMP          true|false (default true) — port-forward each gateway pod's admin :15000
#                 and fetch /config_dump (version + loaded enrichment). Soft-fails on error.
#                 Forced off for INPUT (there is no proxy).
#   DUMP_TIMEOUT  seconds to wait for port-forward/curl (default 15)

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "$REPO_DIR/scripts/lib/gateway.sh"
# shellcheck source=lib/target.sh
source "$REPO_DIR/scripts/lib/target.sh"

CLUSTER="${1:-}"
# Capture before the cluster path resets VERSION from the proxy dump. File renders use it
# as a subtitle label; a cluster graph ignores it.
REQUESTED_VERSION="${VERSION:-}"
STATUS_FLAG="${STATUS:-}"
INPUT="${INPUT:-}"
FILTER="${FILTER:-}"
VIEW="${VIEW:-}"
FILE_MODE=false
HONOR_STATUS=true
if [ -n "$INPUT" ]; then
  if [ -n "$CLUSTER" ] || [ -n "${CONTEXT:-}" ]; then
    echo "Error: pass INPUT= or a cluster (CLUSTER/CONTEXT), not both." >&2
    exit 1
  fi
  FILE_MODE=true
  HONOR_STATUS=false
  [ "$STATUS_FLAG" = "exported" ] && HONOR_STATUS=true
  CLUSTER="$(basename "$INPUT")"
  case "$CLUSTER" in
    *.yaml|*.yml|*.json) CLUSTER="${CLUSTER%.*}" ;;
  esac
else
  solomog_require_cluster "$CLUSTER" graph
  # Resolve the context from CLUSTER (registry/vind) or the CONTEXT override. See lib/target.sh.
  CTX="$(solomog_context "$CLUSTER")"
  # CLUSTER is only a display label from here on (also names the output file); derive
  # one when only CONTEXT= was given (arn:...:cluster/NAME → NAME; vsphere_<n> → <n>).
  CLUSTER="$(solomog_display_name "$CLUSTER" "$CTX")"
fi
SERVE="${SERVE:-false}"
DUMP="${DUMP:-true}"
[ "$FILE_MODE" = true ] && DUMP=false
DUMP_TIMEOUT="${DUMP_TIMEOUT:-15}"
TS="$(date +%Y%m%d-%H%M%S 2>/dev/null || echo graph)"
OUT="${OUT:-$REPO_DIR/.solomog/graph/${CLUSTER}-${TS}.html}"
CYTO="$REPO_DIR/scripts/lib/graph/cytoscape.min.js"

[ -f "$CYTO" ] || { echo "Error: vendored graph lib missing: $CYTO" >&2; exit 1; }
GRAPH_LIB="$REPO_DIR/scripts/lib/graph"
KAGENT_JQ="$REPO_DIR/scripts/lib/graph/kagent.jq"
GHOSTS_JQ="$REPO_DIR/scripts/lib/graph/ghosts.jq"
CLASSIFY_JQ="$REPO_DIR/scripts/lib/graph/classify.jq"
INGEST_RB="$REPO_DIR/scripts/lib/graph/ingest.rb"
[ -f "$KAGENT_JQ" ] || { echo "Error: graph model missing: $KAGENT_JQ" >&2; exit 1; }
[ -f "$GHOSTS_JQ" ] || { echo "Error: graph model missing: $GHOSTS_JQ" >&2; exit 1; }
[ -f "$CLASSIFY_JQ" ] || { echo "Error: graph model missing: $CLASSIFY_JQ" >&2; exit 1; }
[ -f "$INGEST_RB" ] || { echo "Error: graph model missing: $INGEST_RB" >&2; exit 1; }

[ -f "$GRAPH_LIB/merge.jq" ] || { echo "Error: graph model missing: $GRAPH_LIB/merge.jq" >&2; exit 1; }
# shellcheck source=lib/graph/fetch.sh
source "$GRAPH_LIB/fetch.sh"
# One JSON + jq pair per product (lib/graph/products/README.md). GRAPH_PRODUCTS adds a directory
# of extra products; the tests use it.
REG="$(graph_registry "$GRAPH_LIB/products" "${GRAPH_PRODUCTS:-}")"
SNAP_DIR="$(mktemp -d)"
trap 'rm -rf "$SNAP_DIR"' EXIT

# Sanitize raw C0 control bytes (live controllers sometimes write an unescaped newline into
# a status field → invalid JSON → jq bails). Lossless: valid JSON escapes control chars.
_items() {
  local out
  if [ -f "$SNAP_DIR/$1.json" ]; then jq -c 'map(del(._rtype))' "$SNAP_DIR/$1.json"; return; fi
  out="$(kubectl --context "$CTX" get "$1" -A -o json 2>/dev/null | LC_ALL=C tr -d '\000-\037')"
  case "$out" in '') echo '[]' ;; *) printf '%s' "$out" | jq '[.items[]?]' ;; esac
}
# Merge a CRD's items, tagging each with its full resource type (for kubectl hints).
_tagged() { _items "$1" | jq --arg t "$1" 'map(. + {_rtype:$t})'; }
# Namespaced list when the CRD is installed, otherwise []. Cluster-scoped resources
# reject `kubectl get -A` (EnterpriseAgentgatewayRoleBinding).
_when_crd() {
  local res="$1" scope="${2:-ns}" out
  if _has_crd "$res"; then
    if [ "$scope" = cluster ]; then
      out="$(kubectl --context "$CTX" get "$res" -o json 2>/dev/null | LC_ALL=C tr -d '\000-\037' || true)"
      case "$out" in
        '') echo '[]' ;;
        *) printf '%s' "$out" | jq --arg t "$res" '[.items[]? | . + {_rtype:$t}]' ;;
      esac
    else
      _tagged "$res"
    fi
  else
    echo '[]'
  fi
}
# Large lists (pods, deployments, services) go to jq through --slurpfile <(...), never
# --argjson: on a real cluster they exceed ARG_MAX ("argument list too long").
_json() { printf '%s' "$1"; }

# ── File render (INPUT= a file or a directory). No kubectl. ─────────────────
_load_input() {
  local input="$1" list nfiles classified dups skipped defaulted draw_n
  if [ -d "$input" ]; then
    INGEST_ROOT="$(cd "$input" && pwd)"
    export INGEST_ROOT
    list="$(mktemp)"
    find "$INGEST_ROOT" \( -name '.*' -o -name node_modules \) -prune -o -type f \
      \( -name '*.yaml' -o -name '*.yml' -o -name '*.json' \) -print | LC_ALL=C sort > "$list"
    nfiles="$(grep -c . "$list" 2>/dev/null || true)"
    nfiles="${nfiles:-0}"
    if [ "$nfiles" -eq 0 ]; then
      rm -f "$list"
      echo "Error: no .yaml, .yml, or .json files in ${input}" >&2
      exit 1
    fi
    echo "==> Reading ${nfiles} file(s) from '${input}'"
    DOCS="$(ruby "$INGEST_RB" --files-from "$list")" || { rm -f "$list"; exit 1; }
    rm -f "$list"
  elif [ -f "$input" ]; then
    unset INGEST_ROOT
    echo "==> Reading '${input}'"
    DOCS="$(ruby "$INGEST_RB" "$input")" || exit 1
  else
    echo "Error: INPUT is not a file or directory: ${input}" >&2
    exit 1
  fi
  classified="$(jq -c --slurpfile reg <(_json "$REG") -f "$CLASSIFY_JQ" <<EOF
$DOCS
EOF
)" || exit 1
  dups="$(printf '%s' "$classified" | jq -r '.duplicates[] | "  \(.kind) \(.ns)/\(.name)\n" + ([.sources[] | "    " + .] | join("\n"))')"
  if [ -n "$dups" ]; then
    echo "Error: duplicate objects in ${input} (same kind, namespace, and name):" >&2
    printf '%s\n' "$dups" >&2
    exit 1
  fi
  GW="$(printf '%s' "$classified" | jq -c '.gw')"
  RT="$(printf '%s' "$classified" | jq -c '.rt')"
  POL="$(printf '%s' "$classified" | jq -c '.pol')"
  BE="$(printf '%s' "$classified" | jq -c '.be')"
  PODS="$(printf '%s' "$classified" | jq -c '.pods')"
  DEPS="$(printf '%s' "$classified" | jq -c '.deps')"
  GC="$(printf '%s' "$classified" | jq -c '.gc')"
  SVCS="$(printf '%s' "$classified" | jq -c '.svcs')"
  KOBJS="$(printf '%s' "$classified" | jq -c '.kobjs')"
  GRT="$(printf '%s' "$classified" | jq -c '.grt')"
  LS="$(printf '%s' "$classified" | jq -c '.ls')"
  ELS="$(printf '%s' "$classified" | jq -c '.els')"
  SE="$(printf '%s' "$classified" | jq -c '.se')"
  PAR="$(printf '%s' "$classified" | jq -c '.par')"
  IDC="$(printf '%s' "$classified" | jq -c '.idc')"
  MOD="$(printf '%s' "$classified" | jq -c '.mod')"
  EXT="$(printf '%s' "$classified" | jq -c '.ext')"
  SIDE="$(printf '%s' "$classified" | jq -c '.side')"
  printf '%s' "$classified" | jq -c '.snap' > "$SNAP_DIR/snap.json"
  defaulted="$(printf '%s' "$classified" | jq -r '.defaulted')"
  skipped="$(printf '%s' "$classified" | jq -r '.skipped[] | "    \(.kind) ×\(.count)"')"
  [ "$defaulted" != 0 ] && echo "    ${defaulted} object(s) had no namespace; treated as default"
  if [ -n "$skipped" ]; then
    echo "    skipped (not drawn):"
    printf '%s\n' "$skipped"
  fi
  echo "    objects: $(printf '%s' "$classified" | jq -r '.objects')  routes=$(printf '%s' "$RT" | jq 'length') backends=$(printf '%s' "$BE" | jq 'length') policies=$(printf '%s' "$POL" | jq 'length') models=$(printf '%s' "$MOD" | jq 'length') identity=$(printf '%s' "$IDC" | jq 'length')"
  if [ "$HONOR_STATUS" = true ]; then
    echo "    coloring nodes from status in the files (exported). That status was not re-evaluated." >&2
  else
    echo "    status is not evaluated. A connected graph is not an accepted config." >&2
  fi
  echo "    object YAML is embedded in the HTML. Review it before sharing." >&2
}

GRT='[]'; LS='[]'; ELS='[]'; SE='[]'; PAR='[]'; IDC='[]'; MOD='[]'; EXT='[]'; SIDE='[]'
if [ "$FILE_MODE" = true ]; then
  _load_input "$INPUT"
  HAS_KAGENT=false
  HAS_SUBSTRATE=false
  printf '%s' "$KOBJS" | jq -e 'any(.[]; .kind=="Agent" or .kind=="SandboxAgent" or .kind=="AgentTemplate" or .kind=="Harness" or .kind=="AgentHarness" or .kind=="SandboxTemplate" or .kind=="ModelConfig" or .kind=="ModelProviderConfig" or .kind=="RemoteMCPServer" or .kind=="MCPServer" or .kind=="EnterpriseKagentRBACPolicy")' >/dev/null \
    && HAS_KAGENT=true
  printf '%s' "$KOBJS" | jq -e 'any(.[]; .kind=="WorkerPool" or .kind=="SandboxConfig")' >/dev/null \
    && HAS_SUBSTRATE=true
else
if ! _probe="$(kubectl --context "$CTX" get --raw /version 2>&1)"; then
  echo "Error: can't reach context '$CTX' (is cluster '$CLUSTER' up?)." >&2
  echo "  kubectl said:" >&2
  printf '%s\n' "$_probe" | sed 's/^/    /' >&2
  exit 1
fi

# Installed CRDs, fetched once: product detection, and kagent/substrate kinds are only listed
# when served (they span two API groups across kagent 0.10 → 1.0).
CRDS="$(kubectl --context "$CTX" get crd -o name 2>/dev/null | sed 's|^.*/||')"
_has_crd() { printf '%s\n' "$CRDS" | grep -qx "$1"; }

echo "==> Snapshotting gateway / kagent / substrate config on '${CLUSTER}'"
graph_fetch "$CTX" "$SNAP_DIR" "$REG" "$CRDS"
find "$SNAP_DIR" -name '*.json' -print0 | xargs -0 jq -c -s 'add // []' > "$SNAP_DIR/snap.tmp"
mv "$SNAP_DIR/snap.tmp" "$SNAP_DIR/snap.json"
GW="$(_items gateways.gateway.networking.k8s.io)"
RT="$(_items httproutes.gateway.networking.k8s.io)"
POL="$(jq -s 'add' <(_tagged enterpriseagentgatewaypolicies.enterpriseagentgateway.solo.io) <(_tagged agentgatewaypolicies.agentgateway.dev))"
BE="$(jq -s 'add' <(_tagged enterpriseagentgatewaybackends.enterpriseagentgateway.solo.io) <(_tagged agentgatewaybackends.agentgateway.dev))"
# Only the pods the graph draws: gateway data-plane pods and substrate worker pods.
PODS="$(_items pods | jq '[.[] | select(.metadata.labels["gateway.networking.k8s.io/gateway-name"] or .metadata.labels["ate.dev/worker-pool"])]')"
DEPS="$(_items deployments.apps)"
GC="$(_items gatewayclasses.gateway.networking.k8s.io)"
GRT="$(_when_crd grpcroutes.gateway.networking.k8s.io)"
LS="$(_when_crd listenersets.gateway.networking.k8s.io)"
ELS="$(_when_crd enterpriselistenersets.enterprise.solo.io)"
SE="$(_when_crd serviceentries.networking.istio.io)"
PAR="$(jq -s 'add' <(_when_crd agentgatewayparameters.agentgateway.dev) <(_when_crd enterpriseagentgatewayparameters.enterpriseagentgateway.solo.io))"
IDC="$(_when_crd enterpriseidentityconfigs.enterpriseagentgateway.solo.io)"
MOD="$(_when_crd agentgatewaymodels.agentgateway.dev)"
EXT="$(jq -s 'add' <(_when_crd authconfigs.extauth.solo.io) <(_when_crd ratelimitconfigs.ratelimit.solo.io) <(_when_crd wafpolicies.waf.solo.io))"
SIDE="$(jq -s 'add' \
  <(_when_crd enterpriseagentgatewaybudgets.enterpriseagentgateway.solo.io) \
  <(_when_crd enterpriseagentgatewayrolebindings.enterpriseagentgateway.solo.io cluster) \
  <(_when_crd enterpriseagentgatewayrbacpolicies.enterpriseagentgateway.solo.io) \
  <(_when_crd enterpriseagentgatewayexternalsecrets.enterpriseagentgateway.solo.io))"

# kagent (0.10 kagent.dev/v1alpha2; 1.0 api.kagent.dev/v1alpha3 — early 1.0 alphas served
# v1alpha3 under kagent.dev) + Agent Substrate (ate.dev). Fetch whichever are served.
KAGENT_RES="agents agenttemplates harnesses agentharnesses sandboxagents sandboxtemplates modelconfigs modelproviderconfigs remotemcpservers mcpservers"
KRES=""
for r in $KAGENT_RES; do
  for g in api.kagent.dev kagent.dev; do _has_crd "$r.$g" && KRES="$KRES $r.$g"; done
done
for r in enterprisekagentrbacpolicies.enterprisekagent.solo.io workerpools.ate.dev sandboxconfigs.ate.dev; do
  _has_crd "$r" && KRES="$KRES $r"
done
KOBJS='[]'
for r in $KRES; do KOBJS="$(jq -s 'add' <(_json "$KOBJS") <(_tagged "$r"))"; done
HAS_KAGENT=false; HAS_SUBSTRATE=false
{ _has_crd agents.api.kagent.dev || _has_crd agents.kagent.dev; } && HAS_KAGENT=true
_has_crd workerpools.ate.dev && HAS_SUBSTRATE=true

SVCS='[]'
if [ "$HAS_KAGENT" = true ] || [ "$HAS_SUBSTRATE" = true ]; then
  # Services map agentgateway backends onto the kagent / substrate Deployments they front.
  SVCS="$(_items services)"
fi
fi

# ── Which product owns each Gateway and route (lib/graph/ownership.jq). ─────────
# Files with agentgateway policies or backends but no Gateway still count as agentgateway, so a
# route whose Gateway isn't in the files stays with them.
AGW_FILES=false
if [ "$FILE_MODE" = true ] && jq -e -s 'add | length > 0' <(_json "$POL") <(_json "$BE") <(_json "$MOD") >/dev/null; then AGW_FILES=true; fi
jq -c -n --arg agwFiles "$AGW_FILES" --slurpfile snap "$SNAP_DIR/snap.json" --slurpfile reg <(_json "$REG") \
  -f "$GRAPH_LIB/ownership.jq" > "$SNAP_DIR/own.json"
PRESENT="$(jq -r '.present[]' "$SNAP_DIR/own.json")"
ALL_GW="$GW"
# The agentgateway half gets only what agentgateway owns, so another gateway's routes don't
# surface as unused agentgateway config.
_owned_gw() { jq -c --slurpfile own "$SNAP_DIR/own.json" 'map(select($own[0].gateways[.metadata.namespace+"/"+.metadata.name]=="agentgateway"))'; }
_owned_rt() { jq -c --arg t "$1" --slurpfile own "$SNAP_DIR/own.json" \
  'map(select(($own[0].routes[$t+" "+.metadata.namespace+"/"+.metadata.name] // ["agentgateway"]) | index("agentgateway")))'; }
_owned_ls() { jq -c --slurpfile own "$SNAP_DIR/own.json" 'map(select(
  ($own[0].gateways[(.spec.parentRef.namespace // .metadata.namespace)+"/"+(.spec.parentRef.name // "")] // $own[0].fallback)=="agentgateway"))'; }
GW="$(_json "$ALL_GW" | _owned_gw)"
RT="$(_json "$RT" | _owned_rt httproutes.gateway.networking.k8s.io)"
GRT="$(_json "$GRT" | _owned_rt grpcroutes.gateway.networking.k8s.io)"
LS="$(_json "$LS" | _owned_ls)"; ELS="$(_json "$ELS" | _owned_ls)"
other_gw="$(jq -r '[.gateways|to_entries[]|select(.value=="other")|.key]|join(", ")' "$SNAP_DIR/own.json")"
[ -n "$other_gw" ] && echo "    skipped Gateway (its GatewayClass belongs to no product graph knows): ${other_gw}"
other_gc="$(jq -r '[.classes|to_entries[]|select(.value=="other")|.key]|join(", ")' "$SNAP_DIR/own.json")"
[ -n "$other_gc" ] && echo "    skipped GatewayClass (no product graph knows): ${other_gc}"
other_rt="$(jq -r '[.routes|to_entries[]|select(.value==["other"])|.key|split(" ")[1]]|join(", ")' "$SNAP_DIR/own.json")"
[ -n "$other_rt" ] && echo "    skipped route (attached only to a skipped Gateway): ${other_rt}"

GWNAMES="$(echo "$GW" | jq -r '[.[]|.metadata.name]|join(",")')"
HAS_AGW=true; [ -z "$GWNAMES" ] && HAS_AGW=false
# A file render with routes, backends, or policies is still a picture when no Gateway
# was included. On a cluster, those objects without an agentgateway Gateway belong to
# some other gateway and are left out. The kinds other products share (routes, AuthConfig,
# ServiceEntry) count only when no other product claims the files.
if [ "$FILE_MODE" = true ] && [ "$HAS_AGW" = false ]; then
  draw_n="$(jq -s 'add | length' <(_json "$POL") <(_json "$BE") <(_json "$PAR") <(_json "$IDC") <(_json "$MOD") <(_json "$SIDE"))"
  [ -z "$PRESENT" ] && draw_n="$((draw_n + $(jq -s 'add | length' <(_json "$RT") <(_json "$GRT") <(_json "$LS") <(_json "$ELS") <(_json "$SE") <(_json "$EXT"))))"
  [ "$draw_n" != 0 ] && HAS_AGW=true
fi
if [ "$HAS_AGW" = false ] && [ "$HAS_KAGENT" = false ] && [ "$HAS_SUBSTRATE" = false ] && [ -z "$PRESENT" ]; then
  known="$(printf '%s' "$REG" | jq -r '[.[]|select(.label)|.label]|join(", ")')"
  if [ "$FILE_MODE" = true ]; then
    echo "Error: nothing to graph in '${INPUT}'." >&2
    exit 1
  fi
  echo "Nothing to graph on '${CLUSTER}': no config for ${known}, or Agent Substrate." >&2
  exit 0
fi
# What agentgateway may use but its model doesn't draw. The kgateway and Istio models report on
# ReferenceGrants and BackendTLSPolicies themselves.
if [ "$HAS_AGW" = true ]; then
  undrawn="$(jq -r --slurpfile snap "$SNAP_DIR/snap.json" '. as $own | [ $snap[0][]
      | if (.kind | test("^(TCP|TLS|UDP)Route$")) and ($own.routes[._rtype+" "+.metadata.namespace+"/"+.metadata.name] == ["agentgateway"]) then .kind
        elif (.kind == "ReferenceGrant" or .kind == "BackendTLSPolicy") and ($own.present | any(. == "kgateway" or . == "istio") | not) then .kind
        else empty end ] | group_by(.) | map("\(.[0]) ×\(length)") | join(", ")' "$SNAP_DIR/own.json")"
  [ -n "$undrawn" ] && echo "    not drawn for agentgateway: ${undrawn}"
fi
# No agentgateway Gateway on a cluster → leave its half empty.
if [ "$HAS_AGW" = false ]; then
  GW="[]"; RT="[]"; POL="[]"; BE="[]"
  GRT="[]"; LS="[]"; ELS="[]"; SE="[]"; PAR="[]"; IDC="[]"; MOD="[]"; EXT="[]"; SIDE="[]"
fi
EDITION="community"; echo "$GW" | jq -e '.[]|select(.spec.gatewayClassName=="enterprise-agentgateway")' >/dev/null 2>&1 && EDITION="enterprise"

# ── Proxy admin /config_dump (version + loaded enrichment). Soft-fail. ──────────
# Docs: each gateway pod serves admin on :15000; /config_dump includes build info
# (.version) and the runtime-loaded binds/routes/backends/policies. Local port is
# always ephemeral — never hardcode 15000 on the host (may already be in use).
_free_port() {
  python3 -c 'import socket;s=socket.socket();s.bind(("127.0.0.1",0));print(s.getsockname()[1]);s.close()' 2>/dev/null || echo ""
}

# Fetch one pod's /config_dump to stdout. Returns non-zero on failure (stdout empty).
_fetch_one_dump() {
  local ns="$1" pod="$2" local_port pf_pid i out=""
  local_port="$(_free_port)"
  [ -z "$local_port" ] && return 1
  kubectl --context "$CTX" port-forward -n "$ns" "pod/${pod}" "${local_port}:15000" >/dev/null 2>&1 &
  pf_pid=$!
  i=0
  while [ "$i" -lt "$DUMP_TIMEOUT" ]; do
    if out="$(curl -sf -m 2 "http://127.0.0.1:${local_port}/config_dump" 2>/dev/null)" \
       && printf '%s' "$out" | jq -e 'type=="object"' >/dev/null 2>&1; then
      printf '%s' "$out"
      kill "$pf_pid" 2>/dev/null || true
      wait "$pf_pid" 2>/dev/null || true
      return 0
    fi
    # Bail early if the PF process died.
    kill -0 "$pf_pid" 2>/dev/null || break
    i=$((i + 1))
    sleep 1
  done
  kill "$pf_pid" 2>/dev/null || true
  wait "$pf_pid" 2>/dev/null || true
  return 1
}

# Image-tag fallback from a gateway's dataplane pod (no admin port needed).
_image_version_for_gw() {
  local gwn="$1"
  printf '%s' "$PODS" | jq -r --arg g "$gwn" '
    [.[] | select(.metadata.labels["gateway.networking.k8s.io/gateway-name"] == $g)
         | .spec.containers[0].image // empty]
    | first // empty
    | if . == "" then empty else (split(":")|last) end'
}

DUMPS='{}'          # { "ns/name": <config_dump>, ... }
VERSION=""
VERSION_SOURCE="unknown"
GIT_REVISION=""

if [ "$DUMP" = "true" ] && [ "$HAS_AGW" = true ]; then
  echo "==> Fetching proxy /config_dump (admin :15000)…"
  while IFS=$'\t' read -r gw_ns gw_name; do
    [ -z "$gw_name" ] && continue
    # Prefer a Ready Running pod labelled for this gateway.
    pod="$(printf '%s' "$PODS" | jq -r --arg g "$gw_name" --arg ns "$gw_ns" '
      [.[] | select(.metadata.namespace==$ns
                 and .metadata.labels["gateway.networking.k8s.io/gateway-name"]==$g
                 and .status.phase=="Running")
          | .metadata.name] | first // empty')"
    if [ -z "$pod" ]; then
      echo "    ${gw_ns}/${gw_name}: no Running dataplane pod — skip dump" >&2
      continue
    fi
    if dump_json="$(_fetch_one_dump "$gw_ns" "$pod")"; then
      key="${gw_ns}/${gw_name}"
      DUMPS="$(jq -cn --argjson d "$DUMPS" --arg k "$key" --argjson v "$dump_json" '$d + {($k): $v}')"
      ver="$(printf '%s' "$dump_json" | jq -r '.version.version // empty')"
      rev="$(printf '%s' "$dump_json" | jq -r '.version.git_revision // empty')"
      if [ -n "$ver" ]; then
        if [ -z "$VERSION" ]; then
          VERSION="$ver"
          VERSION_SOURCE="config_dump"
          GIT_REVISION="$rev"
        elif [ "$ver" != "$VERSION" ]; then
          echo "    warn: version skew ${gw_ns}/${gw_name}=${ver} vs ${VERSION}" >&2
        fi
      fi
      echo "    ${gw_ns}/${gw_name} (pod ${pod}): dump ok${ver:+ · ${ver}}"
    else
      echo "    ${gw_ns}/${gw_name} (pod ${pod}): dump unavailable — will fall back" >&2
    fi
  done <<EOF
$(echo "$GW" | jq -r '.[]|[.metadata.namespace,.metadata.name]|@tsv')
EOF
fi

# Image-tag fallback when dump didn't yield a version.
if [ "$FILE_MODE" = true ] && [ -n "$REQUESTED_VERSION" ]; then
  VERSION="$REQUESTED_VERSION"
  VERSION_SOURCE="given"
elif [ -z "$VERSION" ] && [ "$HAS_AGW" = true ]; then
  first_gw="$(echo "$GWNAMES" | cut -d, -f1)"
  img_ver="$(_image_version_for_gw "$first_gw")"
  if [ -n "$img_ver" ]; then
    VERSION="$img_ver"
    VERSION_SOURCE="image"
    echo "    version from image tag: ${VERSION}"
  else
    echo "    version: unknown (no dump, no image tag)" >&2
  fi
fi

# Loaded (ns/name) sets from all dumps — union across gateways.
LOADED="$(jq -cn --argjson dumps "$DUMPS" -f "$GRAPH_LIB/loaded.jq")"

# ── Build Cytoscape elements (nodes + edges) from the snapshot. ─────────────────
DATA="$(jq -cn -L "$REPO_DIR/scripts/lib/graph" \
  --slurpfile gw <(_json "$GW") --slurpfile rt <(_json "$RT") --slurpfile pol <(_json "$POL") --slurpfile be <(_json "$BE") \
  --slurpfile pods <(_json "$PODS") --slurpfile deps <(_json "$DEPS") --slurpfile gc <(_json "$GC" | jq -c --slurpfile own "$SNAP_DIR/own.json" 'map(select(($own[0].classes[.metadata.name] // "agentgateway")=="agentgateway"))') \
  --slurpfile grt <(_json "$GRT") --slurpfile ls <(_json "$LS") --slurpfile els <(_json "$ELS") \
  --slurpfile se <(_json "$SE") --slurpfile par <(_json "$PAR") --slurpfile idc <(_json "$IDC") \
  --slurpfile mod <(_json "$MOD") --slurpfile ext <(_json "$EXT") --slurpfile side <(_json "$SIDE") \
  --argjson loaded "$LOADED" \
  --arg cluster "$CLUSTER" --arg edition "$EDITION" \
  --arg version "$VERSION" --arg versionSource "$VERSION_SOURCE" --arg gitRevision "$GIT_REVISION" \
  --arg honorStatus "$HONOR_STATUS" --arg fileMode "$FILE_MODE" -f "$GRAPH_LIB/agentgateway.jq")"

# No agentgateway → drop its half (the jq above still emits an empty frame).
[ "$HAS_AGW" = false ] && DATA="$(printf '%s' "$DATA" | jq -c '.elements=[]')"
# Every agentgateway node belongs to the agentgateway view.
DATA="$(printf '%s' "$DATA" | jq -c '.elements |= map(if (.data.source|not) then .data.product //= "agentgateway" else . end)')"

# ── kagent + Agent Substrate elements (lib/graph/kagent.jq), merged onto the same canvas. ──
KDATA='{"elements":[],"objs":{},"kagentVersion":"","kagentEdition":"","substrateVersion":""}'
if [ "$HAS_KAGENT" = true ] || [ "$HAS_SUBSTRATE" = true ]; then
  KDATA="$(jq -cn -f "$KAGENT_JQ" \
    --arg fileMode "$FILE_MODE" --arg honorStatus "$HONOR_STATUS" \
    --slurpfile kobjs <(_json "$KOBJS") --slurpfile deps <(_json "$DEPS") --slurpfile pods <(_json "$PODS") \
    --slurpfile svcs <(_json "$SVCS") \
    --slurpfile gws <(_json "$GW") \
    --slurpfile rts <(_json "$RT") --slurpfile bes <(_json "$BE"))"
fi
KAGENT_VERSION="$(printf '%s' "$KDATA" | jq -r '.kagentVersion')"
KAGENT_EDITION="$(printf '%s' "$KDATA" | jq -r '.kagentEdition')"
SUBSTRATE_VERSION="$(printf '%s' "$KDATA" | jq -r '.substrateVersion')"
DATA="$(jq -cn --slurpfile d <(_json "$DATA") --slurpfile k <(_json "$KDATA") \
  --argjson agw "$HAS_AGW" --argjson kagent "$HAS_KAGENT" --argjson substrate "$HAS_SUBSTRATE" \
  --arg kv "$KAGENT_VERSION" --arg ke "$KAGENT_EDITION" --arg sv "$SUBSTRATE_VERSION" '
  $d[0] as $d | $d + {elements:($d.elements + $k[0].elements),
        products:{agentgateway:$agw, kagent:$kagent, substrate:$substrate},
        kagentVersion:$kv, kagentEdition:$ke, substrateVersion:$sv}')"

if [ "$HAS_AGW" = true ]; then
  VER_NOTE="${VERSION:-unknown}"
  [ -n "$VERSION_SOURCE" ] && [ "$VERSION_SOURCE" != "unknown" ] && VER_NOTE="${VER_NOTE} (${VERSION_SOURCE})"
  echo "    agentgateway: edition=${EDITION}, version=${VER_NOTE}, gateways=${GWNAMES:-none}"
fi
[ "$HAS_KAGENT" = true ] && echo "    kagent: edition=${KAGENT_EDITION}, version=${KAGENT_VERSION:-unknown}, agents=$(printf '%s' "$KOBJS" | jq '[.[]|select(.kind=="Agent" or .kind=="SandboxAgent")]|length')"
[ "$HAS_SUBSTRATE" = true ] && echo "    substrate: version=${SUBSTRATE_VERSION:-unknown}, worker pools=$(printf '%s' "$KOBJS" | jq '[.[]|select(.kind=="WorkerPool")]|length')"

# Refs whose target is not in the snapshot become ghost nodes (same kind, dashed in the HTML).
DATA="$(jq -cn -f "$GHOSTS_JQ" \
  --arg fileMode "$FILE_MODE" \
  --slurpfile data <(_json "$DATA") \
  --slurpfile gw <(_json "$ALL_GW") \
  --slurpfile rt <(_json "$RT") \
  --slurpfile svcs <(_json "$SVCS"))"

# ── Product models (lib/graph/products/<id>.jq), merged onto the same canvas. ──────
if [ -n "$PRESENT" ]; then
  for p in $PRESENT; do
    model="$GRAPH_LIB/products/$p.jq"
    [ -f "$model" ] || model="${GRAPH_PRODUCTS:-}/$p.jq"
    [ -f "$model" ] || { echo "Error: product '$p' has a registry but no model ($p.jq)" >&2; exit 1; }
    jq -c -n -L "$GRAPH_LIB" --arg fileMode "$FILE_MODE" --arg honorStatus "$HONOR_STATUS" \
      --slurpfile snap "$SNAP_DIR/snap.json" --slurpfile own "$SNAP_DIR/own.json" -f "$model" > "$SNAP_DIR/model.out"
    jq -c --arg id "$p" '{id:$id} + .' "$SNAP_DIR/model.out" >> "$SNAP_DIR/models.jsonl"
    jq -r --arg l "$(printf '%s' "$REG" | jq -r --arg id "$p" '.[]|select(.id==$id)|.label')" \
      '"    \($l): edition=\(.edition // "-"), version=\(.version // "" | if .=="" then "unknown" else . end), objects=\(.objs|length)"' "$SNAP_DIR/model.out"
    undrawn="$(jq -r '.skipped // [] | group_by(.) | map("\(.[0]) ×\(length)") | join(", ")' "$SNAP_DIR/model.out")"
    [ -n "$undrawn" ] && echo "      not drawn: ${undrawn}"
  done
  DATA="$(jq -cn -L "$GRAPH_LIB" --arg fileMode "$FILE_MODE" --arg honorStatus "$HONOR_STATUS" \
    --slurpfile data <(_json "$DATA") --slurpfile models <(jq -s . "$SNAP_DIR/models.jsonl") \
    --slurpfile snap "$SNAP_DIR/snap.json" --slurpfile reg <(_json "$REG") -f "$GRAPH_LIB/merge.jq")"
  KDATA="$(jq -c --slurpfile d <(_json "$DATA") '.objs += $d[0].objs' <(_json "$KDATA"))"
  DATA="$(_json "$DATA" | jq -c 'del(.objs)')"
fi

# Prune edges whose endpoints don't exist (a ghost node is added above for a ref that
# points at nothing; a Gateway that exists but is not agentgateway is left dangling on
# purpose and dropped here). Keeps Cytoscape from erroring on edges with unknown source/target.
DATA="$(printf '%s' "$DATA" | jq -c '
  ([.elements[]|select(.data.source|not)|{key:.data.id, value:true}]|from_entries) as $ids
  | .elements |= map(select((.data.source|not) or ($ids[.data.source] and $ids[.data.target])))')"
NODE_N="$(printf '%s' "$DATA" | jq '[.elements[]|select(.data.source|not)]|length')"
EDGE_N="$(printf '%s' "$DATA" | jq '[.elements[]|select(.data.source)]|length')"
GHOST_N="$(printf '%s' "$DATA" | jq '[.elements[]|select(.data.ghost==true)]|length')"
ghost_note=""
[ "$GHOST_N" != 0 ] && ghost_note=", ${GHOST_N} ghost(s)"
echo "    ${NODE_N} node(s), ${EDGE_N} edge(s)${ghost_note}"

# ── Per-node manifests → inlined YAML (raw + cleaned). We already fetched every object, so
# map each node id to its full object, then render two YAML views: the raw manifest and a
# cleaned one for copy/paste into a new cluster/bundle (kubectl-neat if installed, else a
# built-in strip of server-managed fields). All done at generate time — no extra cluster calls.
EXTRAS="$(jq -s 'add // []' \
  <(_json "$GRT") <(_json "$LS") <(_json "$ELS") <(_json "$SE") <(_json "$PAR") \
  <(_json "$IDC") <(_json "$MOD") <(_json "$EXT") <(_json "$SIDE"))"
MANIFESTS="$(jq -n --slurpfile data <(_json "$DATA") --slurpfile gws <(_json "$GW") --slurpfile rts <(_json "$RT") --slurpfile gcs <(_json "$GC") \
  --slurpfile deps <(_json "$DEPS") --slurpfile pods <(_json "$PODS") --slurpfile bes <(_json "$BE") --slurpfile pols <(_json "$POL") \
  --slurpfile extras <(_json "$EXTRAS") \
  --slurpfile kobjs <(printf '%s' "$KDATA" | jq '.objs') -f "$GRAPH_LIB/manifests.jq")"

_yaml_map() { ruby -ryaml -rjson -e 'h=JSON.parse(STDIN.read);print JSON.generate(h.transform_values{|v| YAML.dump(v)})' 2>/dev/null || echo '{}'; }
RAW_YAML="$(printf '%s' "$MANIFESTS" | _yaml_map)"
# kubectl-neat cleans metadata/status noise for copy/paste, but it also PRUNES empty-valued
# keys — and under .spec an empty object can be a meaningful selector (e.g.
# policies.auth.passthrough: {} chooses JWT passthrough over SigV4). Pruning it silently
# changes behavior on re-apply. So neat for the metadata cleanup, then restore .spec verbatim
# from the original object. All objects go through as one List: one run per object took minutes
# on a large input. If the List doesn't come back whole, use the built-in strip.
CLEANED=""
if command -v kubectl-neat >/dev/null 2>&1; then
  CLEANED="$(printf '%s' "$MANIFESTS" | jq -c '{apiVersion:"v1", kind:"List", items:[.[]]}' | kubectl-neat -f - -o json 2>/dev/null \
    | jq -c --slurpfile m <(_json "$MANIFESTS") '$m[0] as $m | [$m | to_entries[]] as $e | (.items // []) as $n
        | if ($n|length) != ($e|length) then empty else
            reduce range(0; $e|length) as $i ({}; $e[$i].value as $o
              | .[$e[$i].key] = ($n[$i] | if ($o|has("spec")) then .spec = $o.spec else . end)) end' 2>/dev/null || true)"
fi
if [ -n "$CLEANED" ]; then
  CLEAN_BY="kubectl-neat"
  CLEAN_YAML="$(printf '%s' "$CLEANED" | _yaml_map)"
else
  CLEAN_BY="built-in strip"
  CLEAN_YAML="$(printf '%s' "$MANIFESTS" | jq '
    def clean: del(.metadata.managedFields, .metadata.resourceVersion, .metadata.uid,
      .metadata.generation, .metadata.creationTimestamp, .metadata.selfLink, .status,
      .metadata.annotations."kubectl.kubernetes.io/last-applied-configuration")
      | if ((.metadata.annotations // {}) | length)==0 then del(.metadata.annotations) else . end;
    map_values(clean)' | _yaml_map)"
fi
YAML_MAP="$(jq -cn --slurpfile raw <(_json "$RAW_YAML") --slurpfile clean <(_json "$CLEAN_YAML") --arg by "$CLEAN_BY" '
  $raw[0] as $raw | $clean[0] as $clean |
  reduce ($raw|keys[]) as $k ({}; .[$k]={raw:$raw[$k], clean:($clean[$k] // ""), cleanBy:$by})')"
echo "    manifests embedded for $(printf '%s' "$YAML_MAP" | jq 'length') node(s)  (clean via ${CLEAN_BY})"

# ── FILTER: the bundle label each node carries, and the terms the page starts with. ──
# A term matches part of a namespace or bundle name, ignoring case. The page does the filtering.
DATA="$(jq -c --slurpfile m <(_json "$MANIFESTS") --arg filter "$FILTER" '$m[0] as $m | .filter = $filter
  | .elements |= map(if .data.source then . else ($m[.data.id].metadata.labels["solomog.io/bundle"]? // null) as $b
      | if $b then .data.bundle = $b else . end end)' <(_json "$DATA"))"
if [ -n "$FILTER" ]; then
  hits="$(_json "$DATA" | jq '(.filter | ascii_downcase | [splits("[, ]+") | select(. != "")]) as $t
    | [.elements[].data | select((.source|not) and (.ghost|not)) | [.ns, .bundle // empty | select(startswith("(")|not) | ascii_downcase] as $n | select(any($t[]; . as $x | any($n[]; contains($x))))] | length')"
  if [ "$hits" = 0 ]; then
    echo "    warn: FILTER='${FILTER}' matches no namespace or bundle. Showing everything." >&2
    echo "      namespaces: $(_json "$DATA" | jq -r '[.elements[].data|select(.source|not)|.ns|select(. and (startswith("(")|not))]|unique|join(" ")')" >&2
    echo "      bundles: $(_json "$DATA" | jq -r '[.elements[].data.bundle|values]|unique|if length==0 then "(none)" else join(" ") end')" >&2
    DATA="$(_json "$DATA" | jq -c '.filter=""')"
  else echo "    filter '${FILTER}': ${hits} node(s) match, shown with everything on their path"; fi
fi

if [ -n "$VIEW" ]; then
  # Substrate shares the kagent view.
  views="$(_json "$DATA" | jq -r '[.elements[].data | select(.source|not) | (.products // [.product])[] | values | if . == "substrate" then "kagent" else . end] | unique | join(",")')"
  VIEW="$(printf '%s' "$VIEW" | tr '[:upper:]' '[:lower:]' | sed 's/ *, */,/g; s/^ *//; s/ *$//; s/ /-/g')"
  bad="$(jq -rn --arg v "$VIEW" --arg has "$views" '($v|split(",")|map(select(. != "" and . != "all"))) - ($has|split(",")) | join(", ")')"
  [ -n "$bad" ] && echo "    warn: VIEW: nothing here for '${bad}'. Views on this graph: ${views}" >&2
  DATA="$(_json "$DATA" | jq -c --arg v "$VIEW" '.view=$v')"
fi

# Build a compact dump payload for the HTML (per-gateway dumps + summary counts).
DUMP_PAYLOAD="$(jq -cn --argjson dumps "$DUMPS" --arg version "$VERSION" --arg versionSource "$VERSION_SOURCE" --arg gitRevision "$GIT_REVISION" '
  def route_count:
    [.binds[]? | (.listeners // {}) | to_entries[]? | (.value.routes // {}) | keys[]] | length;
  ($dumps | [.[]] | {
    binds:     (map((.binds // []) | length) | add // 0),
    routes:    (map(route_count) | add // 0),
    backends:  (map((.backends // []) | length) | add // 0),
    policies:  (map((.policies // []) | length) | add // 0),
    gateways:  ($dumps | keys | length)
  }) as $summary
  | { version:$version, versionSource:$versionSource, gitRevision:$gitRevision,
      summary:$summary, gateways:$dumps }
')"

# Subtitle: one segment per product present. A file render says so, and does not
# pretend the files were accepted by a controller.
if [ "$FILE_MODE" = true ]; then
  SUBTITLE="files ${CLUSTER}"
  if [ "$HONOR_STATUS" = true ]; then
    SUBTITLE="${SUBTITLE} · exported status"
  else
    SUBTITLE="${SUBTITLE} · status not evaluated"
  fi
else
  SUBTITLE="cluster ${CLUSTER}"
fi
[ "$HAS_AGW" = true ] && SUBTITLE="${SUBTITLE} · agentgateway (${EDITION})${VERSION:+ ${VERSION}}"
[ "$HAS_KAGENT" = true ] && SUBTITLE="${SUBTITLE} · kagent${KAGENT_EDITION:+ (${KAGENT_EDITION})}${KAGENT_VERSION:+ ${KAGENT_VERSION}}"
[ "$HAS_SUBSTRATE" = true ] && SUBTITLE="${SUBTITLE} · substrate${SUBSTRATE_VERSION:+ ${SUBSTRATE_VERSION}}"
if [ -n "$PRESENT" ]; then
  SUBTITLE="${SUBTITLE}$(jq -r --slurpfile reg <(_json "$REG") '.id as $id | " · " + first($reg[0][]|select(.id==$id)|.label)
    + (if (.edition // "")=="" then "" else " (" + .edition + ")" end) + (if (.version // "")=="" then "" else " " + .version end)' "$SNAP_DIR/models.jsonl" | tr -d '\n')"
fi
KINDS="$(printf '%s' "$REG" | jq -c 'map(.kinds // {}) | reduce .[] as $k ({}; . + $k)')"

# Config is untrusted text. A "</script>" in an annotation or an inline response body would end
# the script element, so JSON goes in with every "<" escaped, and plain text goes in as HTML text.
_embed() { printf 'window.%s=' "$1"; printf '%s' "$2" | sed 's/</\\u003c/g'; printf ';\n'; }
_html() { printf '%s' "$1" | sed 's/&/\&amp;/g; s/</\&lt;/g; s/>/\&gt;/g'; }

# ── Assemble the self-contained HTML (vendored Cytoscape + inlined data + app). ─
mkdir -p "$(dirname "$OUT")"
{
  cat <<HTMLHEAD
<!doctype html><html lang="en"><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>solomog graph · $(_html "$CLUSTER")</title>
<style>
HTMLHEAD
  cat "$GRAPH_LIB/page.css"
  cat <<HTMLHEAD
</style></head><body><div id="wrap"><div id="cy"></div>
<div id="grip" title="drag to resize"></div>
<div id="side"><h1>solomog graph</h1><div class="sub">$(_html "$SUBTITLE")</div>
<div id="detail"><div class="empty">Click a node to inspect it, or open the dump panel.</div></div></div></div>
<div id="controls">
  <span id="views"></span>
  <span id="filterbox"><input id="filter" list="filter-names" size="24" placeholder="filter: namespace, bundle" autocomplete="off" spellcheck="false"><datalist id="filter-names"></datalist><button id="filter-clear" title="clear the filter">×</button></span>
  <label><input type="checkbox" id="unused"> unused components</label>
  <label><input type="checkbox" id="aux"> control-plane services</label>
  <label id="collapse-label"><input type="checkbox" id="collapse" checked> group look-alikes</label>
  <button id="relayout">re-layout</button>
  <button id="show-dump" title="proxy /config_dump">dump</button>
</div>
<div id="legend"></div>
<script>
HTMLHEAD
  cat "$CYTO"
  echo '</script><script>'
  _embed SOLOMOG_DATA "$DATA"
  _embed SOLOMOG_YAML "$YAML_MAP"
  _embed SOLOMOG_DUMP "$DUMP_PAYLOAD"
  _embed SOLOMOG_KINDS "$KINDS"
  cat "$GRAPH_LIB/page.js"
  echo '</script></body></html>'
} > "$OUT"

echo "    HTML → ${OUT}  ($(wc -c < "$OUT" | tr -d ' ') bytes)"

# ── Open / serve. ───────────────────────────────────────────────────────────
# The HTML is fully self-contained, so by DEFAULT we just open the file — the task then
# exits cleanly with nothing to stop. OPEN=false just writes it. SERVE=true runs a local
# http server instead (localhost is a secure context → native clipboard copy); stop that
# one with Enter for a clean exit (Ctrl-C signals the whole `task` chain → reported as a
# failure, which is exactly the non-error-that-looks-like-an-error to avoid).
OPEN="${OPEN:-true}"

if [ "$SERVE" != "true" ]; then
  if [ "$OPEN" = "true" ] && command -v open >/dev/null 2>&1; then
    open "$OUT" 2>/dev/null || true
    echo "✓ opened in your browser: ${OUT}"
  else
    echo "✓ graph written: ${OUT}"
    echo "  open it:  open \"$OUT\""
  fi
  exit 0
fi

if ! command -v python3 >/dev/null 2>&1; then
  echo "python3 not found — opening the file directly instead." >&2
  command -v open >/dev/null 2>&1 && open "$OUT" 2>/dev/null || echo "  open \"$OUT\""
  exit 0
fi
PORT="${PORT:-$(python3 -c 'import socket;s=socket.socket();s.bind(("127.0.0.1",0));print(s.getsockname()[1]);s.close()' 2>/dev/null || echo 8765)}"
DIR="$(dirname "$OUT")"; FILE="$(basename "$OUT")"
URL="http://127.0.0.1:${PORT}/${FILE}"
python3 -m http.server "$PORT" --bind 127.0.0.1 --directory "$DIR" >/dev/null 2>&1 &
SRV=$!
cleanup() { kill "$SRV" 2>/dev/null || true; rm -rf "$SNAP_DIR"; }
trap 'cleanup' EXIT
trap 'echo; cleanup; echo "✓ graph server stopped."; exit 0' INT TERM   # Ctrl-C: best-effort clean
[ "$OPEN" = "true" ] && command -v open >/dev/null 2>&1 && open "$URL" 2>/dev/null || true
echo "✓ serving at ${URL}"
if [ -t 0 ]; then
  printf '  Press Enter to stop the server and finish.\n'
  read -r _ || true          # clean exit — no signal, so `task`/wrapper see success
else
  echo "  (Ctrl-C to stop)"; wait "$SRV" 2>/dev/null || true
fi
cleanup
echo "✓ graph server stopped."
exit 0
