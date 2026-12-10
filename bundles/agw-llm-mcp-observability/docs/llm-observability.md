# Agentgateway LLM-specific observability

This page is a cheatsheet for observing LLM traffic through Solo Enterprise for agentgateway
**2026.7.1 LTS**. It lists the LLM signals that the proxy emits, gives the queries you're likely to
want first, and links to the full documentation for setup steps. The behavior on this page was
tested on 2026.7.1-patch.2. For what changes in 2026.11.1 LTS, see
[Changes in 2026.11.1 LTS](#changes-in-2026111-lts).

Every LLM request produces all three signals. A metric tells you that something changed, a trace
shows one request end to end, and the access log line carries the per-request detail, such as the
model, token counts, and cost.

## Metrics

Each proxy pod exposes Prometheus metrics on port `15020` at `/metrics`. To see the raw output, run
`curl -s localhost:15020/metrics | grep gen_ai` against a port-forwarded proxy pod.

| Metric | Type | What it measures |
|---|---|---|
| `agentgateway_gen_ai_client_token_usage` | Histogram | Tokens per request, by `gen_ai_token_type`. See the note after this table. |
| `agentgateway_gen_ai_server_request_duration` | Histogram | Total LLM request duration, in seconds. |
| `agentgateway_gen_ai_server_time_to_first_token` | Histogram | Time to the first token, in seconds. Streamed responses only. |
| `agentgateway_gen_ai_server_time_per_output_token` | Histogram | Time from the first token to the end of the response, divided by the output token count, in seconds. Streamed responses only. |
| `agentgateway_gen_ai_client_cost_usd_total` | Counter | Cumulative USD cost of the requests that the [model cost catalog](https://docs.solo.io/agentgateway/kubernetes/2026.7.1/documentation/llm/cost-controls/costs/) prices. |
| `agentgateway_cost_catalog_lookups_total` | Counter | Cost catalog lookups by `status`: `Exact`, `Unpriced`, `Missing`, or `NoCatalog`. Shows whether your catalog prices your traffic. |
| `agentgateway_guardrail_checks_total` | Counter | Every guardrail check, by `phase` (`Request`, `Response`) and `action` (`Allow`, `Mask`, `Reject`, `FailOpen`). It has no other labels, so you can't break it down by route or model. |
| `agentgateway_requests_total` | Counter | All HTTP requests. Filter on `protocol="llm"` for LLM traffic. `reason` says where a request ended, such as `Upstream` or `Guardrail`. |

`gen_ai_token_type` takes four values: `input`, `output`, `input_cache_read`, and
`input_cache_write`. The cache series count a subset of the input tokens. For example, for an
OpenAI request that reports 42 prompt tokens, 10 of them cached, `input` records 42 and
`input_cache_read` records 10. Don't add the cache series to `input`.

The `gen_ai_*` and cost metrics share these labels:

- `gen_ai_operation_name`: on 2026.7.1, this label is always `chat`, including for embeddings
  requests. To tell chat and embeddings apart, use the `gen_ai.operation.name` field in the access
  log or the span, which reports the operation correctly.
- `gen_ai_system`: the provider, such as `openai` or `aws.bedrock`.
- `gen_ai_request_model` and `gen_ai_response_model`: the model the client asked for, and the model
  the provider reports that it served.
- `gateway`, `listener`, `route`, and `route_rule`: where the request entered.

On patch.2, `gen_ai_request_model` records whatever model name the client sends, so a client that
sends many different names creates a new series for each one. 2026.7.1-patch.7 and later cap each
model label at 1,000 distinct values and record the rest as `_OTHER`.

### Starter queries

```promql
# Tokens per second, by model and token type
sum by (gen_ai_request_model, gen_ai_token_type) (
  rate(agentgateway_gen_ai_client_token_usage_sum[5m]))

# p95 time to first token, by model (streamed requests)
histogram_quantile(0.95, sum by (le, gen_ai_request_model) (
  rate(agentgateway_gen_ai_server_time_to_first_token_bucket[5m])))

# p95 end-to-end LLM latency, by route
histogram_quantile(0.95, sum by (le, route) (
  rate(agentgateway_gen_ai_server_request_duration_bucket[5m])))

# LLM error rate, by route and failure reason
sum by (route, status, reason) (
  rate(agentgateway_requests_total{protocol="llm", status=~"4..|5.."}[5m]))

# Spend per hour, by model (requires a cost catalog)
sum by (gen_ai_request_model) (
  increase(agentgateway_gen_ai_client_cost_usd_total[1h]))

# Requests that a guardrail rejected or masked
sum by (phase, action) (
  rate(agentgateway_guardrail_checks_total{action=~"Reject|Mask"}[5m]))
```

### Custom labels

To break metrics down by a dimension that isn't built in, such as a team or an application, add a
label with a CEL expression under `frontend.metrics.attributes.add` in the policy. The label is
added to the request, LLM, and MCP metrics, but not to `agentgateway_guardrail_checks_total`. When
the expression can't be evaluated, for example because the header is missing, the label value is
`unknown`.

Keep custom labels low cardinality. A label per user or per token multiplies the number of series
in Prometheus. For per-user usage, use the access log instead.

Sources: [LLM metrics and logs](https://docs.solo.io/agentgateway/kubernetes/2026.7.1/documentation/llm/observability/),
[Data plane metrics](https://docs.solo.io/agentgateway/kubernetes/2026.7.1/documentation/observability/metrics/dataplane/),
[Cost tracking](https://docs.solo.io/agentgateway/kubernetes/2026.7.1/documentation/llm/cost-controls/cost-tracking/)

## Traces

The proxy exports spans over OpenTelemetry Protocol (OTLP) to the collector that you name in
`frontend.tracing`. An LLM request span is named after the HTTP method and the route's path match,
such as `POST /openai/*`. It carries the same `gen_ai.*` attributes as the access log, so you can
move from a slow span to its model and token counts without a second lookup. When the cost catalog
prices the model, the span also carries the cost breakdown: `agw.ai.usage.cost.total`,
`agw.ai.usage.cost.input`, `agw.ai.usage.cost.output`, and `agw.ai.usage.cost.cache_read`.

Set `frontend.tracing` in only one policy per Gateway. If two policies set it, both report
`Accepted` and `Attached`, but only one takes effect, and the other's span attributes silently
disappear. If a policy already sets `frontend.tracing`, add your attributes to that policy.

Sources: [Set up tracing](https://docs.solo.io/agentgateway/kubernetes/2026.7.1/documentation/observability/traces/setup/),
[Trace attribute reference](https://docs.solo.io/agentgateway/kubernetes/2026.7.1/documentation/observability/traces/attribute-reference/),
[OpenTelemetry stack](https://docs.solo.io/agentgateway/kubernetes/2026.7.1/documentation/observability/otel-stack/)

## Logs

The proxy writes one access log line per request to stdout. For LLM requests, the line includes
these fields without any configuration:

| Field | Meaning |
|---|---|
| `gen_ai.operation.name` | The operation, such as `chat` or `embeddings`. |
| `gen_ai.provider.name` | The provider that served the request. |
| `gen_ai.request.model`, `gen_ai.response.model` | The requested and served model. |
| `gen_ai.usage.input_tokens`, `gen_ai.usage.output_tokens` | Token counts for this request. |
| `gen_ai.usage.cache_read.input_tokens`, `gen_ai.usage.cache_creation.input_tokens` | Prompt cache reads and writes, when the provider reports them. |
| `gen_ai.request.temperature`, `gen_ai.request.max_tokens`, `gen_ai.request.top_p` | Request parameters, when the client sets them. |
| `agw.ai.usage.cost.total` | Realized USD cost of the request. Present only when the cost catalog prices the model. |
| `agw.ai.original_model` | The model the client asked for, when a route rewrote it. |
| `reason`, `error` | Why the gateway itself rejected the request, such as `reason=Guardrail`. Absent when the request reached the provider, even if the provider returned an error. |
| `trace.id`, `span.id` | Correlation with the trace. |

The 2026.7.1 [Model costs](https://docs.solo.io/agentgateway/kubernetes/2026.7.1/documentation/llm/cost-controls/costs/)
page says that the log always includes `agw.ai.usage.cost.total`, set to `0` for a model that the
catalog can't price. On 2026.7.1-patch.2, the field is absent instead. To find unpriced traffic,
use `agentgateway_cost_catalog_lookups_total{status!="Exact"}`.

### Fields you add with CEL

Some LLM data is collected only when a policy asks for it. Add these under
`frontend.accessLog.attributes.add`, `frontend.tracing.attributes.add`, or both. For every
variable you can use, see the [CEL reference](https://docs.solo.io/agentgateway/kubernetes/2026.7.1/reference/cel/).

| CEL expression | What it adds |
|---|---|
| `llm.toolCalls` | The tool or function calls in the model response: name, ID, and arguments. |
| `llm.prompt` | The prompt messages. |
| `llm.completion` | The completion text. |
| `llm.cost`, `llm.costRates` | The cost breakdown and the rates applied. |
| `llm.timeToFirstToken`, `llm.timePerOutputToken` | Per-request latency. Streamed responses only. |
| `llm.cachedInputTokens`, `llm.reasoningTokens` | Token detail beyond the default fields. |
| `jwt.sub`, or a header such as `request.headers["x-team"]` | Who made the request, for per-user or per-team usage. |

`llm.prompt`, `llm.completion`, and `llm.toolCalls` make the proxy read the request or response
body, and they can put sensitive data in your log store. Attach them only to the routes where you
need them, not to the whole Gateway.

For prompt and response logging to a dedicated platform, such as Langfuse or LangSmith, see
[LLM observability integrations](https://docs.solo.io/agentgateway/kubernetes/2026.7.1/integrations/llm/observability/).

### Example policy

This policy turns on tracing, adds tool calls and the caller identity to the log and the span, and
adds a team label to metrics. Replace the Gateway, the namespaces, and the collector Service with
your own. If you also use the example policy from the MCP cheatsheet, merge the two into one
policy, because only one policy per Gateway can set `frontend.tracing`.

```yaml
apiVersion: enterpriseagentgateway.solo.io/v1alpha1
kind: EnterpriseAgentgatewayPolicy
metadata:
  name: llm-telemetry
  namespace: agentgateway-system     # same namespace as the Gateway
spec:
  targetRefs:
    - group: gateway.networking.k8s.io
      kind: Gateway
      name: agentgateway-proxy
  frontend:
    accessLog:
      attributes:
        add:
          - name: llm.tool_calls
            expression: llm.toolCalls
          - name: caller
            expression: jwt.sub
          - name: llm.time_to_first_token
            expression: llm.timeToFirstToken
    tracing:
      backendRef:
        kind: Service
        name: opentelemetry-collector
        namespace: telemetry
        port: 4317
      protocol: GRPC
      randomSampling: "true"
      attributes:
        add:
          - name: gen_ai.tool_calls
            expression: llm.toolCalls
          - name: caller
            expression: jwt.sub
    metrics:
      attributes:
        add:
          - name: team
            expression: request.headers["x-team"]
```

If an expression can't be evaluated, for example `jwt.sub` on a request without a token, the proxy
omits that attribute from the log line and the span. In metrics, the label value becomes
`unknown`. The request itself isn't affected.

Sources: [LLM metrics and logs](https://docs.solo.io/agentgateway/kubernetes/2026.7.1/documentation/llm/observability/),
[View access logs](https://docs.solo.io/agentgateway/kubernetes/2026.7.1/documentation/observability/access-logs/view/),
[Export access logs](https://docs.solo.io/agentgateway/kubernetes/2026.7.1/documentation/observability/access-logs/export/)

## Changes in 2026.11.1 LTS

The 2026.7.1 metric names and labels on this page are unchanged in 2026.11.1. The upgrade changes
or adds the following:

- The `gen_ai_operation_name` metric label reports the real operation, such as `embeddings`,
  instead of always `chat`.
- The model labels are capped at 1,000 distinct values, as in 2026.7.1-patch.7.
- `agentgateway_gen_ai_server_inter_chunk_latency`, a histogram of the gap between streamed chunks.
- Normalized token counts. `llm.inputTokens` and `gen_ai.usage.input_tokens` include cached tokens
  for every provider, and `llm.providerInputTokens` and `llm.providerTotalTokens` report the count
  exactly as the provider sent it.
- Default log fields for reasoning tokens (`gen_ai.usage.reasoning_tokens`), latency
  (`agw.ai.time_to_first_token`, `agw.ai.time_per_output_token`), and guardrail outcomes
  (`agw.ai.guardrails`).

The 2026.7.1 page for [LLM metrics and logs](https://docs.solo.io/agentgateway/kubernetes/2026.7.1/documentation/llm/observability/)
includes a "Token usage fields" section that describes the normalized counts and
`llm.providerInputTokens`. Those fields aren't in the 2026.7.1 release. On 2026.7.1, read token
counts as the provider reports them.

Source: [LLM metrics and logs, 2026.11.1](https://docs.solo.io/agentgateway/kubernetes/2026.11.1/documentation/llm/observability/)
