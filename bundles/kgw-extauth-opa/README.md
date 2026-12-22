# kgw-extauth-opa — kgateway extauth (OPA IP allowlist) and rate limiting, production shape

Solo Enterprise for kgateway with a dedicated GatewayClass whose parameters run the shared
extauth and rate limiter at two replicas each, with CPU requests and PodDisruptionBudgets, and a
Gateway with an HPA. Extauth evaluates a Rego source-IP allowlist read from `X-Forwarded-For`;
the tests tell a policy denial from an extauth timeout (both are 403s) and show a per-client
rate limit. Needs enterprise kgateway and metrics-server on the cluster; the bundle installs neither.

```bash
solomog vind:create CLUSTER=kgw
solomog kgateway metrics-server CLUSTER=kgw KGATEWAY_HA=true
solomog apply BUNDLE=kgw-extauth-opa CLUSTER=kgw
solomog test BUNDLE=kgw-extauth-opa CLUSTER=kgw
```

Status, tests, gotchas, cleanup: [docs/details.md](docs/details.md).
