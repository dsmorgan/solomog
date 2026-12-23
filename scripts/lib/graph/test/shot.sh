#!/usr/bin/env bash
# shot.sh <graph.html> <out.png> [view] [unused=true]: screenshot a rendered graph with headless Chrome.
set -euo pipefail
source "$(cd "$(dirname "$0")" && pwd)/render.sh"
VIEW="${3:-}" UNUSED="${4:-false}" python3 "$REPO_DIR/scripts/lib/graph/test/instrument.py" "$1" \
  | sed 's/<pre id="state">/<pre id="state" hidden>/; s/p\.id=.state.;/p.id="state";p.hidden=true;/' > "$TEST_TMP/p.html"
"$CHROME" --headless=new --disable-gpu --no-first-run --user-data-dir="$TEST_TMP/profile" --window-size="${SIZE:-2000,1200}" \
  --virtual-time-budget=4000 --screenshot="$2" "file://$TEST_TMP/p.html" 2>/dev/null
echo "$2"
