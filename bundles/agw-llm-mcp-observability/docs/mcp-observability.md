# Agentgateway MCP-specific observability

This page is a cheatsheet for observing Model Context Protocol (MCP) traffic through Solo Enterprise
for agentgateway **2026.7.1 LTS**. It lists the MCP signals that the proxy emits, gives the queries
you're likely to want first, and links to the full documentation for setup steps. The behavior on
this page was tested on 2026.7.1-patch.2. For what changes in 2026.11.1 LTS, see
[Changes in 2026.11.1 LTS](#changes-in-2026111-lts).

Every MCP request produces all three signals. A metric tells you that something changed, a trace
shows one request end to end, and the access log line carries the per-request detail, such as the
MCP method, the tool, and the session.

## Metrics

Each proxy pod exposes Prometheus metrics on port `15020` at `/metrics`. To see the raw output, run
`curl -s localhost:15020/metrics | grep mcp` against a port-forwarded proxy pod.

| Metric | Type | What it measures |
|---|---|---|
| `agentgateway_mcp_requests_total` | Counter | MCP JSON-RPC requests, by method and by tool, prompt, or resource. |
| `agentgateway_requests_total` | Counter | All HTTP requests, including MCP ones. Labels include `status` and `reason`. |

`agentgateway_mcp_requests_total` is the only MCP-specific metric. It has these labels:

- `method`: the JSON-RPC method, such as `initialize`, `tools/list`, or `tools/call`.
- `resource_type`: `tool`, `prompt`, or `resource`.
- `server`: the MCP target that the request went to.
- `resource`: the tool or prompt name, or the resource URI.
- `gateway`, `listener`, `route`, and `route_rule`: where the request entered.

For list methods, such as `tools/list`, `resource_type`, `server`, and `resource` are all
`unknown`, because the request names no single target or resource.

The proxy counts a request in this metric only when it can read an MCP method from it. A request
that fails before that point, such as one that authentication rejects, appears only in
`agentgateway_requests_total`. For those requests, `protocol` is `http` rather than `mcp` and
`backend` is `unknown`, because the proxy hasn't reached the MCP backend yet. To see every outcome
for an MCP route, filter `agentgateway_requests_total` on `route` rather than on `protocol`.

On 2026.7.1, neither metric shows on its own whether a tool call failed. An MCP server reports a
tool failure as a result with `"isError": true` inside a successful HTTP 200 response. To count
tool failures in Prometheus, add the `tool_error` custom label from the
[example policy](#example-policy).

On patch.2, the `resource` label records whatever tool name the client sends, including names that
don't exist. 2026.7.1-patch.7 and later cap it at 1,000 distinct values and record unknown tools
as `_OTHER`.

### Starter queries

```promql
# Tool calls per second, by MCP server and tool
sum by (server, resource) (
  rate(agentgateway_mcp_requests_total{method="tools/call"}[5m]))

# MCP traffic mix, by method
sum by (method) (rate(agentgateway_mcp_requests_total[5m]))

# Failures on an MCP route, by status and reason (replace the route)
sum by (status, reason) (
  rate(agentgateway_requests_total{route="<namespace>/<route>", status=~"4..|5.."}[5m]))

# Tool failures per second, by tool (requires the tool_error custom label)
sum by (server, resource) (
  rate(agentgateway_mcp_requests_total{method="tools/call", tool_error="true"}[5m]))
```

`reason` tells you where a request failed. For example, `JwtAuth` means authentication rejected
it, and `MCP` means the MCP layer did, such as a request without a valid session ID.

Clients also send `GET` requests to open a server-sent events stream. A server either holds the
stream open, which shows as a `200` with a long duration, or returns `405` if it doesn't offer
one. Exclude `method="GET"` from `agentgateway_requests_total` when you measure MCP errors or
latency.

### Custom labels

To break metrics down by a dimension that isn't built in, such as a team or an agent, add a label
with a CEL expression under `frontend.metrics.attributes.add` in the policy. The label is added to
the request, LLM, and MCP metrics. When the expression can't be evaluated, for example because the
header is missing, the label value is `unknown`. Keep custom labels low cardinality. For per-user
detail, use the access log instead.

Sources: [Data plane metrics](https://docs.solo.io/agentgateway/kubernetes/2026.7.1/documentation/observability/metrics/dataplane/),
[About MCP](https://docs.solo.io/agentgateway/kubernetes/2026.7.1/documentation/mcp/about/)

## Traces

The proxy exports spans over OpenTelemetry Protocol (OTLP) to the collector that you name in
`frontend.tracing`. Each MCP request produces two spans:

- **The request span**, named after the HTTP method and the route's path match, such as
  `POST /mcp/*`. It carries the same `mcp.*` attributes as the access log, so you can move from a
  slow span to its method, tool, and session without a second lookup.
- **A child span**, named after the MCP method and target, such as `tools/call everything`, or the
  method alone for list methods, such as `tools/list`. It carries no attributes.

To find a tool call, search on the `mcp.method.name` or `gen_ai.tool.name` attribute.

Set `frontend.tracing` in only one policy per Gateway. If two policies set it, both report
`Accepted` and `Attached`, but only one takes effect, and the other's span attributes silently
disappear. If a policy already sets `frontend.tracing`, add your attributes to that policy.

Sources: [Set up tracing](https://docs.solo.io/agentgateway/kubernetes/2026.7.1/documentation/observability/traces/setup/),
[Trace attribute reference](https://docs.solo.io/agentgateway/kubernetes/2026.7.1/documentation/observability/traces/attribute-reference/),
[OpenTelemetry stack](https://docs.solo.io/agentgateway/kubernetes/2026.7.1/documentation/observability/otel-stack/)

## Logs

The proxy writes one access log line per request to stdout. For MCP requests, the line includes
these fields without any configuration:

| Field | Meaning |
|---|---|
| `mcp.method.name` | The JSON-RPC method, such as `tools/call`. |
| `mcp.session.id` | The MCP session. Use it to group every request from one client session. |
| `mcp.target` | The MCP server that the request went to. |
| `gen_ai.tool.name` | The tool, on `tools/call` requests. |
| `mcp.resource.type`, `mcp.resource.uri` | The resource and its URI, on `resources/read` requests. |
| `reason`, `error` | Why the gateway itself rejected the request, such as `reason=JwtAuth`. |
| `trace.id`, `span.id` | Correlation with the trace. |

### Fields you add with CEL

Some MCP data is collected only when a policy asks for it. Add these under
`frontend.accessLog.attributes.add`, `frontend.tracing.attributes.add`, or both. For every
variable you can use, see the [CEL reference](https://docs.solo.io/agentgateway/kubernetes/2026.7.1/reference/cel/).

| CEL expression | What it adds |
|---|---|
| `mcp.tool.arguments` | The arguments the client passed to the tool. |
| `mcp.tool.result` | The result the tool returned. A tool failure is a result with `"isError": true`. |
| `mcp.tool.result.isError` | Only the failure flag: `true` for a failed call, omitted for a successful one. |
| `mcp.tool.error` | The error, only when the server answers with a JSON-RPC error object instead of a result. Most tool failures arrive as an `isError` result, so this stays unset for them. |
| `jwt.sub`, or a header such as `request.headers["x-agent-name"]` | Who made the request. |

`mcp.tool.arguments` and `mcp.tool.result` can put sensitive data in your log store. Attach them
only to the routes where you need them, not to the whole Gateway. To record failures without the
payload, use `mcp.tool.result.isError`.

### Example policy

This policy turns on tracing, adds tool arguments, the tool failure flag, and the caller identity
to the log and the span, and adds `agent` and `tool_error` labels to metrics. Replace the Gateway,
the namespaces, and the collector Service with your own. If you also use the example policy from
the LLM cheatsheet, merge the two into one policy, because only one policy per Gateway can set
`frontend.tracing`.

```yaml
apiVersion: enterpriseagentgateway.solo.io/v1alpha1
kind: EnterpriseAgentgatewayPolicy
metadata:
  name: mcp-telemetry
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
          - name: mcp.tool.arguments
            expression: mcp.tool.arguments
          - name: mcp.tool.is_error
            expression: mcp.tool.result.isError
          - name: caller
            expression: jwt.sub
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
          - name: mcp.tool.is_error
            expression: mcp.tool.result.isError
          - name: caller
            expression: jwt.sub
    metrics:
      attributes:
        add:
          - name: agent
            expression: request.headers["x-agent-name"]
          - name: tool_error
            expression: string(mcp.tool.result.isError)
```

`tool_error` is `true` on a failed tool call. On every other request it's `unknown`, or `false` if
the server sets the flag explicitly, so it adds at most three values to each series.

If an expression can't be evaluated, for example `jwt.sub` on a request without a token, the proxy
omits that attribute from the log line and the span. In metrics, the label value becomes
`unknown`. The request itself isn't affected.

Sources: [View access logs](https://docs.solo.io/agentgateway/kubernetes/2026.7.1/documentation/observability/access-logs/view/),
[Export access logs](https://docs.solo.io/agentgateway/kubernetes/2026.7.1/documentation/observability/access-logs/export/)

## Changes in 2026.11.1 LTS

The 2026.7.1 metric, labels, and log fields on this page are unchanged in 2026.11.1. The upgrade
adds the following:

- An `outcome` label on `agentgateway_mcp_requests_total`, with the values `success`, `tool_error`,
  `protocol_error`, `gateway_error`, and `unknown`. Tool failures become visible in metrics without
  a custom label, for example with
  `rate(agentgateway_mcp_requests_total{outcome="tool_error"}[5m])`.
- The `resource` label cap of 1,000 distinct values, as in 2026.7.1-patch.7.
- The request span is named after the MCP method, such as `tools/call`, instead of `POST /mcp/*`.
- Default log fields for JSON-RPC errors: `mcp.error.code` and `mcp.error.message`.
