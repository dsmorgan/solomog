#!/usr/bin/env bash
# graph-capture.sh — save the objects `solomog graph` reads from a cluster as a test fixture.
#
# Usage: graph-capture.sh <context> <namespace-regex> [drop-name-regex] > scripts/testdata/graph/<product>/<name>.json
#   The regex picks the namespaced objects to keep. Cluster-scoped objects are all kept.
#   drop-name-regex removes objects by name, for example the leftovers of a private bundle.
#
# Read-only. Secrets and ConfigMaps are never read. Server-managed fields, annotations, and
# everything in Deployments and Pods that the graph doesn't use (env, args, volumes) are dropped.
# Status stays, for STATUS=exported. Read the result before you commit it.
set -euo pipefail
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$DIR/lib/graph/fetch.sh"
[ $# -ge 2 ] || { sed -n '4,6p' "$0" >&2; exit 1; }
tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT
crds="$(kubectl --context "$1" get crd -o name | sed 's|^.*/||')"
graph_fetch "$1" "$tmp" "$(graph_registry "$DIR/lib/graph/products")" "$crds"
find "$tmp" -name '*.json' -print0 | xargs -0 jq -s --arg ns "$2" --arg drop "${3:-^$}" '
  def tidy: del(._rtype, .metadata.managedFields, .metadata.uid, .metadata.resourceVersion, .metadata.creationTimestamp, .metadata.selfLink)
    | .metadata.annotations |= ((. // {}) | with_entries(select((.key | test("solomog\\.io|istio\\.io|solo\\.io")) and .key != "sidecar.istio.io/status")))
    | if (.metadata.annotations|length) == 0 then del(.metadata.annotations) else . end
    | del(.metadata.ownerReferences[]?.uid);
  def container: {name, image, resources, restartPolicy} | with_entries(select(.value != null and .value != {}));
  def podspec: {containers:[.containers[]|container], initContainers:[.initContainers[]?|container], nodeName, serviceAccountName} | with_entries(select(.value != null and .value != []));
  add | map(select((.metadata.namespace // null) == null or (.metadata.namespace | test($ns))) | select(.metadata.name | test($drop) | not) | tidy
    | if .kind == "Deployment" then .spec = {replicas:.spec.replicas, selector:.spec.selector, template:{metadata:{labels:.spec.template.metadata.labels, annotations:((.spec.template.metadata.annotations // {}) | with_entries(select(.key|test("istio"))))}, spec:(.spec.template.spec|podspec)}}
        | .status |= {replicas, readyReplicas, conditions:null} | del(.status.conditions)
      elif .kind == "Pod" then .spec |= podspec | .status = {phase:.status.phase}
      elif .kind == "Service" then .spec |= {type, ports, selector} | .status = {} else . end)
  | sort_by(.kind, .metadata.namespace, .metadata.name) | {apiVersion:"v1", kind:"List", items:.}'
