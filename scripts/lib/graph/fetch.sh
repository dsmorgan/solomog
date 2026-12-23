# shellcheck shell=bash
# fetch.sh — read the resources a graph needs from a cluster, in parallel, into one file each.
# Sourced by graph.sh and graph-capture.sh.

# graph_registry <products-dir> [extra-dir]: every product registry as one JSON array on stdout.
graph_registry() {
  local d
  for d in "$@"; do if [ -n "$d" ]; then find "$d" -maxdepth 1 -name '*.json' -print; fi; done \
    | LC_ALL=C sort | tr '\n' '\0' | xargs -0 jq -s 'sort_by(.order)'
}

# _graph_fetch_one <context> <dir> <resource> <ns|cluster>. Writes <dir>/<resource>.json, an array
# with each object tagged _rtype. Raw C0 control bytes are dropped: live controllers sometimes
# write an unescaped newline into a status field, and jq rejects that. Lossless for valid JSON.
_graph_fetch_one() {
  local all="-A" out="$2/$3.json"
  [ "$4" = cluster ] && all=""
  # shellcheck disable=SC2086
  if ! kubectl --context "$1" get "$3" $all -o json 2>"$out.err" | LC_ALL=C tr -d '\000-\037' \
      | jq -c --arg t "$3" '[.items[]? | . + {_rtype:$t}]' > "$out" 2>/dev/null || [ ! -s "$out" ]; then
    echo "    warn: couldn't read $3: $(head -1 "$out.err")" >&2
    echo '[]' > "$out"
  fi
}
export -f _graph_fetch_one

# graph_fetch <context> <dir> <registry-json> <installed-crds>: fetch what the registry lists and
# the cluster serves. Eight at a time.
graph_fetch() {
  printf '%s' "$3" | jq -r --arg crds "$4" '($crds | split("\n")) as $c
      | [.[].resources[]] | unique_by(.name)[]
      | select((.name as $n | $c | index($n)) or .name == "pods" or .name == "services" or (.name | endswith(".apps")))
      | .name + " " + (.scope // "ns")' \
    | xargs -P 8 -L 1 bash -c 'set -o pipefail; _graph_fetch_one "$0" "$1" "$2" "$3"' "$1" "$2"
}
