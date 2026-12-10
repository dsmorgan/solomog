# agw-llm-mcp-observability: details

The two cheatsheets, [llm-observability.md](llm-observability.md) and
[mcp-observability.md](mcp-observability.md), are the deliverables. This bundle exists to keep them
honest: every claim a test can reach is asserted against a live gateway, with exact values where
the mock makes them predictable.

## Status

| | |
|---|---|
| **Covers** | LLM and MCP metrics on `:15020`, access log fields (default and CEL), OTLP trace spans and attributes, custom metric labels, the cost catalog, prompt guard counters, JWT rejections, and the PromQL in both cheatsheets |
| **Needs** | Solo Enterprise for agentgateway with `expose`. `monitoring` is optional; without it, test 70 skips. No credentials. |
| **Versions** | Written for and verified on agentgateway **v2026.7.1-patch.2**. Test 10 warns on any other version. `@modelcontextprotocol/server-everything@2026.8.31`, OpenTelemetry Collector 0.120.0. |
| **Clash-safe** | **No.** The bundle sets the Gateway's `infrastructure.parametersRef` (for the cost catalog) and owns the Gateway-level `frontend` telemetry policy. It conflicts with `agw-policy-logging`, `agw-trace-exchanged-token`, and the tracing policy that `agentgateway:ui` applies. Use a dedicated cluster. |
| **Verified** | 2026-12-10 on vind `obs`: tests 10–70 pass. |

## How the tests stay exact

- The mock LLM (`10-mock-llm.yaml`) returns fixed usage: 42 prompt tokens (10 of them cached) and 7
  completion tokens per chat request, and 5 prompt tokens per embeddings request. The model in the
  response is the request model plus `-2026-01-01`. Model `obs-fail` returns 500. A request with
  `tools` gets a `tool_calls` reply, and `stream: true` returns SSE with usage in the last chunk.
- Each test run picks a run tag, sends it as the `x-team` header, and filters on it. The telemetry
  policy turns `x-team` into a metric label (`team`), a log field (`obs.team`), and a span
  attribute. Earlier runs never leak into the counts.
- The cost catalog prices `obs-model` at $1, $2, and $0.50 per million input, output, and cache-read
  tokens. One chat request costs $0.000051.

## Tests

| Test | Checks |
|---|---|
| `10-preflight` | Version, workloads ready, all four policies `Accepted` and `Attached`, Gateway `parametersRef`, and a smoke request on each route |
| `20-llm-metrics` | Token sums by type (input 168, output 28, cache read 40), embeddings labeled `chat`, TTFT and TPOT recorded for streams only, cost total and catalog lookups (`Exact` 4, `Missing` 1), guardrail check counters and their labels, `requests_total` for an upstream 500 and a guardrail 403, the `agent` custom label, and the uncapped model label |
| `30-llm-logs` | Default `gen_ai.*` and `agw.ai.*` fields and every CEL field in the cheatsheet. No cost field when the model is unpriced, no `reason` on an upstream 500, and no `caller` without a JWT. |
| `40-mcp-metrics` | `mcp_requests_total` labels per method (list methods are `unknown`), no `outcome` label, a tool failure is an HTTP 200, the `tool_error` custom label, a session-less request is 400 `reason=MCP`, and a JWT 401 is `protocol=http`, `backend=unknown` |
| `50-mcp-logs` | Default `mcp.*` fields. A tool failure lands in `mcp.tool.result` as `isError`, and `mcp.tool.error` stays unset. Also checks `caller` from the JWT and `reason` on the 401 and the 400. |
| `60-traces` | Span names, the MCP child span (`tools/call everything`) and its parent link, the `gen_ai.*` and cost attributes on LLM spans, and the CEL attributes on MCP spans |
| `70-promql` | Extracts every `promql` block from both cheatsheets and checks that each returns a series from Prometheus. Retries for up to about three minutes to cover the scrape interval. |

`TESTS=<prefix>` runs one. Each test sends its own traffic, so any test runs alone.

## What the bundle found in the earlier drafts

The earlier cheatsheets were written from the docs. These claims were wrong on 2026.7.1-patch.2, and
the bundled cheatsheets correct them:

- There are four token types: `input`, `output`, `input_cache_read`, and `input_cache_write`. For
  OpenAI, `input` already includes cached tokens, so adding the cache series double-counts.
- Time to first token and time per output token are recorded for streamed requests only.
- `agentgateway_guardrail_checks_total` has only `phase` and `action` labels. Custom labels, route,
  and model never appear on it, and it counts `Allow` results too.
- A custom label that can't be evaluated is recorded as `unknown`, not omitted.
- Embeddings requests are labeled `gen_ai_operation_name="chat"` in metrics, though the log says
  `embeddings`.
- For MCP list methods (`tools/list`, `prompts/list`), `resource_type`, `server`, and `resource` are
  all `unknown`.
- A JWT 401 on an MCP route never reaches `mcp_requests_total`. It shows in `requests_total` with
  `protocol="http"` and `backend="unknown"`.
- A tool failure is an HTTP 200 with `isError: true` in the result. It is invisible to status-code
  queries. `mcp.tool.error` is set only for a JSON-RPC error.
- A `GET` with a session is a long-lived SSE stream (200). Without a session, the MCP layer returns
  400 with `reason=MCP`.
- The span carrying the attributes is the request span (`POST /<path>/*`). The MCP child span
  (`<method> <target>`) carries none.
- `reason` and `error` appear in the log only when the gateway itself rejects a request, not for an
  upstream error.

## Product docs that disagree with patch.2

- The **Model costs** page says the log always carries `agw.ai.usage.cost.total`, set to `0` for an
  unpriced model. On patch.2 the field is absent for an unpriced model (test 30).
- The 2026.7.1 **LLM metrics and logs** page has a "Token usage fields" section describing
  normalized counts and `llm.providerInputTokens`. Those fields aren't in the 2026.7.1 build.

## Not covered by a test

These claims in the cheatsheets come from source (`agentgateway-enterprise` at the
`v2026.7.1-patch.2` and `v2026.11.1-patch.1` tags), not from traffic:

- **`mcp.tool.error` set to a JSON-RPC error.** `server-everything` never returns one.
- **`input_cache_write` tokens.** The OpenAI mock has no cache-write usage field.
- **Everything under "Changes in 2026.11.1 LTS"** in both cheatsheets.
- **Two policies setting `frontend.tracing` on one Gateway.** Checked by hand: both report
  `Accepted` and `Attached`, but only one takes effect, with no warning. The test policy was
  removed afterward. There is no automated test, because the check replaces the bundle's own
  tracing.

## Gotchas

- **`22-attach-parameters.sh` restarts the proxy.** Changing `parametersRef` rolls the Gateway
  Deployment, so the first requests after an apply can fail while the new pod starts. The hook
  waits for the rollout.
- **The collector's debug exporter is the trace store.** Test 60 reads `kubectl logs` from
  `obs-otel-collector`. A collector restart loses earlier spans, but each test sends its own.
- **Prometheus scrapes every 30 seconds.** Test 70 sends traffic in rounds until every query
  returns a series.
