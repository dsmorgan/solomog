#!/usr/bin/env bash
# Run every graph test (test-graph-*.sh) at the same time. No cluster needed.
set -uo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")" || exit 1
tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT
rc=0; pids=""
for t in test-graph-*.sh; do bash "$t" > "$tmp/$t.log" 2>&1 & pids="$pids $!:$t"; done
for p in $pids; do
  t="${p#*:}"
  if wait "${p%%:*}"; then echo "PASS  $t  ($(grep -c '^  PASS' "$tmp/$t.log") checks)"
  else rc=1; echo "FAIL  $t"; grep -v '^  PASS' "$tmp/$t.log" | sed 's/^/      /'; fi
done
exit "$rc"
