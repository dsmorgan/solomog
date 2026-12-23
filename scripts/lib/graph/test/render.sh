# shellcheck shell=bash
# render.sh — helpers for test-graph*.sh. Source it, then finish the script with graph_test_done.
REPO_DIR="${REPO_DIR:-$(cd "$(dirname "${BASH_SOURCE[0]}")/../../../.." && pwd)}"
GRAPH="$REPO_DIR/scripts/graph.sh"
FIX="$REPO_DIR/scripts/testdata/graph"
TEST_TMP="$(mktemp -d)"; trap 'rm -rf "$TEST_TMP"' EXIT
FAIL=0
pass() { echo "  PASS  $*"; }
fail() { echo "  FAIL  $*"; FAIL=$((FAIL + 1)); }
assert_eq() { if [ "$2" = "$3" ]; then pass "$1"; else fail "$1 (got=$(printf '%q' "$2") want=$(printf '%q' "$3"))"; fi; }
assert_contains() { case "$2" in *"$3"*) pass "$1" ;; *) fail "$1 (missing $(printf '%q' "$3"))" ;; esac; }
assert_not_contains() { case "$2" in *"$3"*) fail "$1 (unexpected $(printf '%q' "$3"))" ;; *) pass "$1" ;; esac; }

# render VAR=value...: run graph.sh on files. Sets OUT_HTML, OUT_LOG, OUT_RC and D (the page data).
render() {
  OUT_HTML="$(mktemp -d "$TEST_TMP/r.XXXXXX")/graph.html"; OUT_RC=0; D='{"elements":[]}'
  OUT_LOG="$(env OPEN=false OUT="$OUT_HTML" "$@" bash "$GRAPH" 2>&1)" || OUT_RC=$?
  [ -f "$OUT_HTML" ] && D="$(sed -n 's/^.*window\.SOLOMOG_DATA=\(.*\);$/\1/p' "$OUT_HTML")"
  return 0
}
q() { printf '%s' "$D" | jq -r "$@"; }
# nf <node id> <jq path>: one field of a node, "absent" when the node isn't drawn.
nf() { q --arg id "$1" "[.elements[]|select(.data.id==\$id)|.data][0] | if .==null then \"absent\" else ($2) end"; }
# en <source> <target> <rel>: number of edges. The rel matches without its ×N suffix.
en() { q --arg s "$1" --arg t "$2" --arg r "$3" '[.elements[].data|select(.source==$s and .target==$t and (.relation // .rel)==$r)]|length'; }
# integrity: every edge has both ends, and ids are unique.
assert_integrity() {
  assert_eq "$1: no dangling edges" "$(q '([.elements[].data|select(.source|not)|{key:.id,value:1}]|from_entries) as $i | [.elements[].data|select(.source)|select(($i[.source] and $i[.target])|not)]|length')" 0
  assert_eq "$1: ids are unique" "$(q '[.elements[].data.id]|group_by(.)|map(select(length>1)|.[0])|join(" ")')" ""
}
graph_test_done() { echo; if [ "$FAIL" -eq 0 ]; then echo ok; else echo "$FAIL failed"; exit 1; fi; }

# page_state <html> [view] [unused]: what the browser draws, as JSON
# {views, legend, detail, nodes:[{id,x,y,shape,color,w,h,classes}], edges:n}. Needs Chrome; prints nothing without it.
CHROME="${CHROME:-/Applications/Google Chrome.app/Contents/MacOS/Google Chrome}"
page_state() {
  [ -x "$CHROME" ] || return 0
  local tmp; tmp="$(mktemp -d "$TEST_TMP/p.XXXXXX")"
  VIEW="${2:-}" UNUSED="${3:-false}" python3 "$REPO_DIR/scripts/lib/graph/test/instrument.py" "$1" > "$tmp/p.html"
  "$CHROME" --headless=new --disable-gpu --no-first-run --user-data-dir="$tmp/profile" --window-size=1600,1000 \
    --virtual-time-budget=4000 --dump-dom "file://$tmp/p.html" 2>/dev/null \
    | python3 -c 'import sys,re,html; m=re.search(r"<pre id=\"state\">(.*?)</pre>", sys.stdin.read(), re.S); print(html.unescape(m.group(1)) if m else "null")'
}
