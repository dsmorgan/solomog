# agw-llm-mcp-observability — verify the LLM and MCP observability cheatsheets against a live gateway

Two cheatsheets in [docs/](docs/) list the metrics, log fields, and trace attributes that
agentgateway emits for LLM and MCP traffic. This bundle sends deterministic traffic (a mock
OpenAI server, `server-everything` over MCP, and a JWT route) and checks that each signal the
cheatsheets name shows up with the values they describe. No API keys are needed. The monitoring
add-on is optional and only adds the PromQL check (test 70).

```bash
AGENTGATEWAY_VERSION=v2026.7.1-patch.2 solomog agentgateway monitoring expose apply BUNDLE=agw-llm-mcp-observability CLUSTER=<c>
solomog test BUNDLE=agw-llm-mcp-observability CLUSTER=<c>
solomog test BUNDLE=agw-llm-mcp-observability CLUSTER=<c> TESTS=20   # one signal area
```

Status, tests, findings, and what is not covered: [docs/details.md](docs/details.md).
