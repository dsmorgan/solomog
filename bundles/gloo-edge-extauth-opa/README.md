# gloo-edge-extauth-opa — Gloo Edge extauth sidecar with an OPA (Rego) IP allowlist

Classic Gloo Edge Enterprise (gateway-proxy plus the VirtualService/AuthConfig API) with extauth
running as a sidecar in the gateway-proxy pod, evaluating a Rego source-IP allowlist read from
`X-Forwarded-For`. Shows how to tell a policy denial from an extauth timeout, since both are 403s.
Installs through the `gloo-edge` product with `GLOO_EDGE_EXTAUTH=sidecar`. Needs `GLOO_GATEWAY_LICENSE_KEY` in `.env`.

```bash
solomog vind:create CLUSTER=geopa
solomog apply BUNDLE=gloo-edge-extauth-opa CLUSTER=geopa
GLOO_EDGE_VERSION=1.21.17 solomog apply BUNDLE=gloo-edge-extauth-opa CLUSTER=geopa   # another line
solomog test BUNDLE=gloo-edge-extauth-opa CLUSTER=geopa
```

Status, knobs, tests, findings: [docs/details.md](docs/details.md).
