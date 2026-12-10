#!/usr/bin/env bash
# Shared helpers for the agw-llm-mcp-observability tests. Sourced, never executed: it lives in
# helpers/ because solomog runs every tests/*.sh as a test case.
#
# THE RUN TAG. Every test sends its traffic with `x-team: $OBS_RUN`, a value unique to that test
# run. The telemetry policy turns x-team into a metric label (team), a log field (obs.team), and a
# span attribute (obs.team), so each test reads back ONLY its own series, lines, and spans. That
# is what lets the assertions be exact ("input tokens = 168") instead of "a number went up".
#
# The one exception is agentgateway_guardrail_checks_total, which carries no custom labels; the
# guardrail test compares before and after.

OBS_NS=agentgateway-system
OBS_RUN="${OBS_RUN:-r$(date +%s)$$}"
OBS_BODY="${TMPDIR:-/tmp}/obs-body.$$"
OBS_MCP_PROTO="2025-06-18"
OBS_FAIL=0

obs_require_env() {
  if [ -z "${HOST:-}" ] || [ -z "${CONTEXT:-}" ]; then
    echo "✗ HOST/CONTEXT not set. Run through: solomog test BUNDLE=agw-llm-mcp-observability CLUSTER=<c>" >&2
    exit 1
  fi
  GATEWAY="${GATEWAY:-agw}"
}

obs_k() { kubectl --context "$CONTEXT" "$@"; }

ok()   { echo "   ✓ $*"; }
bad()  { echo "   ✗ $*"; OBS_FAIL=1; }
obs_finish() {
  local name="$1"
  if [ "$OBS_FAIL" -eq 0 ]; then echo "PASS $name"; else echo "FAIL $name"; fi
  exit "$OBS_FAIL"
}

# --- LLM ------------------------------------------------------------------------------------

# obs_llm <route> <api-path> <json> [extra curl args...] -> prints the HTTP code; body in $OBS_BODY
obs_llm() {
  local route="$1" api="$2" body="$3"; shift 3
  : > "$OBS_BODY"
  curl -sS -o "$OBS_BODY" -w '%{http_code}' "https://${HOST}/${route}${api}" \
    -H 'content-type: application/json' -H "x-team: ${OBS_RUN}" "$@" -d "$body" 2>/dev/null
}

obs_chat_body() {  # obs_chat_body <model> <prompt> [extra json fields, leading comma]
  printf '{"model":"%s","messages":[{"role":"user","content":"%s"}]%s}' "$1" "$2" "${3:-}"
}

OBS_TOOLS=',"tools":[{"type":"function","function":{"name":"get_weather","parameters":{"type":"object","properties":{"city":{"type":"string"}}}}}]'

# The standard LLM traffic set. Counts the assertions depend on:
#   obs-model on /obs-llm: 4 requests (2 plain, 1 streamed, 1 tool call) -> 168 input, 28 output,
#                          40 cache-read tokens; 1 streamed; cost 4 x 0.000051
#   obs-embed:             1 embeddings request, 5 input tokens
#   obs-fail:              1 HTTP 500
#   obs-unpriced-<run>:    1 request, not in the cost catalog, model name unique to the run
#   /obs-llm-guard:        1 rejected (OBS-BLOCK-ME), 1 allowed
obs_llm_traffic() {
  local c
  c=$(obs_llm obs-llm /v1/chat/completions "$(obs_chat_body obs-model "hello ${OBS_RUN}" ',"temperature":0.5,"max_tokens":50')")
  [ "$c" = 200 ] || bad "plain chat returned HTTP $c: $(head -c 200 "$OBS_BODY")"
  c=$(obs_llm obs-llm /v1/chat/completions "$(obs_chat_body obs-model "again ${OBS_RUN}")" -H 'x-agent-name: obs-agent')
  [ "$c" = 200 ] || bad "second chat returned HTTP $c"
  c=$(obs_llm obs-llm /v1/chat/completions "$(obs_chat_body obs-model "stream ${OBS_RUN}" ',"stream":true')")
  [ "$c" = 200 ] || bad "streamed chat returned HTTP $c"
  c=$(obs_llm obs-llm /v1/chat/completions "$(obs_chat_body obs-model "weather ${OBS_RUN}" "$OBS_TOOLS")")
  [ "$c" = 200 ] || bad "tool-call chat returned HTTP $c"
  c=$(obs_llm obs-llm /v1/embeddings "{\"model\":\"obs-embed\",\"input\":\"embed ${OBS_RUN}\"}")
  [ "$c" = 200 ] || bad "embeddings returned HTTP $c"
  c=$(obs_llm obs-llm /v1/chat/completions "$(obs_chat_body obs-fail "fail ${OBS_RUN}")")
  [ "$c" = 500 ] || bad "obs-fail returned HTTP $c, expected the mock's 500"
  c=$(obs_llm obs-llm /v1/chat/completions "$(obs_chat_body "obs-unpriced-${OBS_RUN}" "unpriced ${OBS_RUN}")")
  [ "$c" = 200 ] || bad "unpriced chat returned HTTP $c"
  c=$(obs_llm obs-llm-guard /v1/chat/completions "$(obs_chat_body obs-model "please OBS-BLOCK-ME ${OBS_RUN}")")
  [ "$c" = 403 ] || bad "guarded prompt returned HTTP $c, expected 403"
  c=$(obs_llm obs-llm-guard /v1/chat/completions "$(obs_chat_body obs-model "harmless ${OBS_RUN}")")
  [ "$c" = 200 ] || bad "allowed prompt on the guard route returned HTTP $c"
}

# --- MCP ------------------------------------------------------------------------------------

# obs_mcp <path> <session> <json> [extra curl args...] -> prints the HTTP code; body in $OBS_BODY
obs_mcp() {
  local path="$1" sid="$2" payload="$3"; shift 3
  : > "$OBS_BODY"
  curl -sS -o "$OBS_BODY" -w '%{http_code}' "https://${HOST}${path}" \
    -H 'Content-Type: application/json' -H 'Accept: application/json, text/event-stream' \
    -H "Mcp-Session-Id: ${sid}" -H "MCP-Protocol-Version: ${OBS_MCP_PROTO}" \
    -H "x-team: ${OBS_RUN}" "$@" -d "$payload" 2>/dev/null
}

# obs_mcp_init <path> [extra curl args...] -> prints the session id; empty on failure
obs_mcp_init() {
  local path="$1"; shift
  local hdr code
  hdr=$(mktemp)
  code=$(curl -sS -D "$hdr" -o "$OBS_BODY" -w '%{http_code}' "https://${HOST}${path}" \
    -H 'Content-Type: application/json' -H 'Accept: application/json, text/event-stream' \
    -H "x-team: ${OBS_RUN}" "$@" \
    -d "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"initialize\",\"params\":{\"protocolVersion\":\"${OBS_MCP_PROTO}\",\"capabilities\":{},\"clientInfo\":{\"name\":\"obs\",\"version\":\"1\"}}}" 2>/dev/null)
  if [ "$code" = 200 ]; then
    tr -d '\r' < "$hdr" | awk 'tolower($1)=="mcp-session-id:"{print $2}'
  else
    echo "    initialize on ${path} returned HTTP ${code}" >&2
  fi
  rm -f "$hdr"
}

obs_tool() {  # obs_tool <path> <sid> <id> <tool> <args-json> [extra curl args...]
  local path="$1" sid="$2" id="$3" tool="$4" args="$5"; shift 5
  obs_mcp "$path" "$sid" "{\"jsonrpc\":\"2.0\",\"id\":${id},\"method\":\"tools/call\",\"params\":{\"name\":\"${tool}\",\"arguments\":${args}}}" "$@"
}

# The standard MCP traffic set on /obs-mcp (one session), plus the JWT route:
#   tools/list, prompts/list            list methods (no single target or resource)
#   tools/call echo                     success, canary in the result
#   tools/call get-sum {"a":"x"}        tool failure: isError=true inside an HTTP 200
#   tools/call no-such-<run>            a tool that does not exist, name unique to the run
#   prompts/get simple-prompt           resource_type=prompt
#   resources/read architecture.md      resource_type=resource
#   tools/list with no session          400, reason=MCP (rejected by the MCP layer)
#   /obs-mcp-auth without a token       401 rejected before the MCP layer
#   /obs-mcp-auth with a token          caller = jwt.sub (obs-user)
OBS_RESOURCE_URI="demo://resource/static/document/architecture.md"
obs_mcp_traffic() {
  local sid c
  sid=$(obs_mcp_init /obs-mcp)
  [ -n "$sid" ] || { bad "MCP initialize on /obs-mcp failed"; return; }
  obs_mcp /obs-mcp "$sid" '{"jsonrpc":"2.0","method":"notifications/initialized"}' >/dev/null
  c=$(obs_mcp /obs-mcp "$sid" '{"jsonrpc":"2.0","id":2,"method":"tools/list"}');   [ "$c" = 200 ] || bad "tools/list HTTP $c"
  c=$(obs_mcp /obs-mcp "$sid" '{"jsonrpc":"2.0","id":3,"method":"prompts/list"}'); [ "$c" = 200 ] || bad "prompts/list HTTP $c"
  c=$(obs_tool /obs-mcp "$sid" 4 echo "{\"message\":\"canary-${OBS_RUN}\"}")
  { [ "$c" = 200 ] && grep -q "canary-${OBS_RUN}" "$OBS_BODY"; } || bad "echo HTTP $c without the canary"
  c=$(obs_tool /obs-mcp "$sid" 5 get-sum '{"a":"x","b":2}')
  { [ "$c" = 200 ] && grep -q '"isError":true' "$OBS_BODY"; } || bad "get-sum with bad args: HTTP $c, expected 200 + isError"
  c=$(obs_tool /obs-mcp "$sid" 6 "no-such-${OBS_RUN}" '{}');                     [ "$c" = 200 ] || bad "unknown tool HTTP $c"
  c=$(obs_mcp /obs-mcp "$sid" '{"jsonrpc":"2.0","id":7,"method":"prompts/get","params":{"name":"simple-prompt"}}')
  [ "$c" = 200 ] || bad "prompts/get HTTP $c"
  c=$(obs_mcp /obs-mcp "$sid" "{\"jsonrpc\":\"2.0\",\"id\":8,\"method\":\"resources/read\",\"params\":{\"uri\":\"${OBS_RESOURCE_URI}\"}}")
  [ "$c" = 200 ] || bad "resources/read HTTP $c"
  # One deliberate MCP-layer rejection: a request with no session. 400, reason=MCP.
  c=$(curl -sS -o /dev/null -w '%{http_code}' "https://${HOST}/obs-mcp" -H "x-team: ${OBS_RUN}" \
        -H 'Content-Type: application/json' -H 'Accept: application/json, text/event-stream' \
        -d '{"jsonrpc":"2.0","id":9,"method":"tools/list"}' 2>/dev/null)
  [ "$c" = 400 ] || bad "a session-less MCP request returned HTTP $c, expected 400"

  c=$(curl -sS -o /dev/null -w '%{http_code}' "https://${HOST}/obs-mcp-auth" -H "x-team: ${OBS_RUN}" \
        -H 'Content-Type: application/json' -H 'Accept: application/json, text/event-stream' \
        -d '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{}}' 2>/dev/null)
  [ "$c" = 401 ] || bad "/obs-mcp-auth without a token returned HTTP $c, expected 401"
  local jwt asid
  jwt=$(obs_mint_jwt obs-user) || { bad "could not mint a JWT (Secret obs-lab/obs-jwt-key missing? re-apply)"; return; }
  asid=$(obs_mcp_init /obs-mcp-auth -H "Authorization: Bearer ${jwt}")
  [ -n "$asid" ] || bad "/obs-mcp-auth with a valid token: initialize failed"
}

# obs_mint_jwt <sub> -> an RS256 token signed with the key 51-mcp-jwt.sh generated
obs_mint_jwt() {
  local sub="$1" key now hdr pay sig
  key=$(mktemp)
  obs_k get secret obs-jwt-key -n obs-lab -o jsonpath='{.data.key\.pem}' 2>/dev/null | base64 -d > "$key"
  [ -s "$key" ] || { rm -f "$key"; return 1; }
  now=$(date +%s)
  b64url() { base64 | tr -d '=\n' | tr '/+' '_-'; }
  hdr=$(printf '{"alg":"RS256","typ":"JWT","kid":"obs-1"}' | b64url)
  pay=$(printf '{"iss":"https://obs-lab.test","aud":"obs","sub":"%s","iat":%s,"exp":%s}' "$sub" "$now" $((now + 600)) | b64url)
  sig=$(printf '%s.%s' "$hdr" "$pay" | openssl dgst -sha256 -sign "$key" | b64url)
  rm -f "$key"
  printf '%s.%s.%s' "$hdr" "$pay" "$sig"
}

# --- reading the signals --------------------------------------------------------------------

# obs_scrape <file>: the proxy's /metrics, through a port-forward on a free local port.
obs_scrape() {
  local out="$1" port pf i
  port=$(( 20000 + RANDOM % 20000 ))
  obs_k port-forward -n "$OBS_NS" "deploy/${GATEWAY}" "${port}:15020" >/dev/null 2>&1 &
  pf=$!
  for i in 1 2 3 4 5 6 7 8 9 10; do
    curl -s -o "$out" "http://127.0.0.1:${port}/metrics" 2>/dev/null && [ -s "$out" ] && break
    sleep 1
  done
  kill "$pf" 2>/dev/null; wait "$pf" 2>/dev/null
  [ -s "$out" ]
}

# obs_sum <file> <metric> [label="value" ...] -> the sum of every matching sample (0 if none).
# A sample matches when its name is exactly <metric> and it contains every label pair given.
obs_sum() {
  local file="$1" metric="$2"; shift 2
  OBS_WANT="$(printf '%s\037' "$@")" awk -v m="$metric" '
    BEGIN { n = split(ENVIRON["OBS_WANT"], w, "\037") }
    index($0, m "{") == 1 || $1 == m {
      for (i = 1; i <= n; i++) if (w[i] != "" && index($0, w[i]) == 0) next
      s += $NF; hit = 1
    }
    END { if (hit) printf "%.10g\n", s; else print 0 }' "$file"
}

# obs_has <file> <metric> [label="value" ...] -> true if any sample matches
obs_has() { [ "$(obs_count "$@")" -gt 0 ]; }
# obs_count <file> <metric> [label="value" ...] -> the number of matching series
obs_count() {
  local file="$1" metric="$2"; shift 2
  OBS_WANT="$(printf '%s\037' "$@")" awk -v m="$metric" '
    BEGIN { n = split(ENVIRON["OBS_WANT"], w, "\037") }
    index($0, m "{") == 1 { for (i = 1; i <= n; i++) if (w[i] != "" && index($0, w[i]) == 0) next; c++ }
    END { print c + 0 }' "$file"
}

# obs_logs <file>: the proxy's access log lines for THIS run (they carry obs.team="<run>").
# Retries briefly: kubectl logs can lag the request by a second or two.
obs_logs() {
  local out="$1" i
  for i in 1 2 3 4 5 6 7 8; do
    obs_k logs -n "$OBS_NS" "deploy/${GATEWAY}" --since=10m 2>/dev/null | grep -F "obs.team=\"${OBS_RUN}\"" > "$out"
    [ -s "$out" ] && [ "${2:-1}" -le "$(wc -l < "$out")" ] && return 0
    sleep 2
  done
  [ -s "$out" ]
}

# obs_spans <file>: every span the collector printed in the last 10 minutes, one block per span,
# blocks separated by a line "----". Spans export in batches, so poll until this run's appear.
obs_spans() {
  local out="$1" i
  for i in $(seq 1 15); do
    obs_k logs -n obs-lab deploy/obs-otel-collector --since=10m 2>/dev/null \
      | awk '/^Span #/{print "----"} {print}' > "$out"
    grep -qF "obs.team: Str(${OBS_RUN})" "$out" && return 0
    sleep 2
  done
  return 1
}

# obs_span_blocks <spans-file> <needle> -> every span block containing <needle>
# (line-based, because macOS awk takes only a one-character record separator)
obs_span_blocks() {
  awk -v n="$2" '
    function flush() { if (blk != "" && index(blk, n)) printf "%s----\n", blk; blk = "" }
    $0 == "----" { flush(); next }
    { blk = blk $0 "\n" }
    END { flush() }' "$1"
}

# obs_span_field <block> <attribute> -> the attribute value from a span block, e.g. Str(x) -> x
obs_span_field() {
  printf '%s\n' "$1" | awk -v a="$2" '
    index($0, "-> " a ": ") { sub(/^.*-> [^:]+: [A-Za-z]+\(/, ""); sub(/\)$/, ""); print; exit }'
}
