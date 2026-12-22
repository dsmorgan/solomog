# gloo-edge-extauth-opa: details

## Status

| | |
|---|---|
| Covers | Classic Gloo Edge Enterprise with extauth as a gateway-proxy sidecar (Unix socket), an `opaAuth` AuthConfig with Rego from a ConfigMap, and how the two kinds of extauth 403 look in logs and stats |
| Needs | vind cluster, `GLOO_GATEWAY_LICENSE_KEY` in `.env`. No external services |
| Versions | `GLOO_EDGE_VERSION` from `versions.env`: gloo-ee **1.22.9** since 2026-12-21. First built on 1.21.1, where extauth reported OPA v1.13.1 at startup. Kubernetes 1.36.5 (vind), which is probably newer than Gloo Edge supports; it ran without trouble |
| Clash-safe | Namespaces `gloo-system` (the gloo-ee release) and `edgeopa`. Don't combine with the `gloo-gateway` product on one cluster: both use `gloo-system` |
| Verified | 2026-12-14 on vind `geopa` (arm64, 16-core Docker VM), 1.21.1: **5/5**. 2026-12-21 on 1.22.9 through the `gloo-edge` product: **5/5** |

## How the install works

`10-install-gloo-edge.sh` renders this bundle's tuning (replicas, resources, access log, Envoy
args, extauth timeout) into a values file and passes it to the `gloo-edge` product through
`gloo_edge_sync` (`scripts/lib/gloo-edge.sh`), with `GLOO_EDGE_EXTAUTH=sidecar`. The product
owns the chart, version and license. Pass the same knobs on every `apply`, or Helm reverts them.

Until 2026-12-21 the hook ran its own `helm upgrade --install`, because `solomog gloo-gateway`
installs the same chart in Kubernetes Gateway API mode.

## Knobs (environment, on the `apply` line)

| Variable | Default | Meaning |
|---|---|---|
| `GLOO_EDGE_VERSION` | `versions.env` (1.22.9) | Chart and image version. A version pin: prefix the shell (`GLOO_EDGE_VERSION=1.21.17 solomog apply …`), not a trailing `KEY=` |
| `EDGEOPA_REPLICAS` | 1 | gateway-proxy replicas. Test helpers sum stats and search logs across every pod |
| `EDGEOPA_PROXY_CPU_REQUEST` | 50m | `gateway-proxy` container CPU request |
| `EDGEOPA_PROXY_CPU_LIMIT` | 1 | `gateway-proxy` container CPU limit |
| `EDGEOPA_EXTAUTH_CPU_REQUEST` | unset | `extauth` container CPU request. Unset renders no `resources` at all, as a default install does |
| `EDGEOPA_EXTAUTH_CPU_LIMIT` | unset | `extauth` container CPU limit. When set, the chart also sets `GOMAXPROCS` from it |
| `EDGEOPA_EXTAUTH_LOG_LEVEL` | unset (info) | Extauth `LOG_LEVEL` (`debug`, `info`, `warn`, `error`) |
| `EDGEOPA_EXTAUTH_TIMEOUT` | unset (200ms) | `Settings.extauth.requestTimeout` |
| `EDGEOPA_ENVOY_CONCURRENCY` | unset (one worker per node core) | Envoy `--concurrency`, via `gatewayProxies.gatewayProxy.extraEnvoyArgs` |

## Files

| File | Does |
|---|---|
| `01-namespaces.yaml` | `gloo-system`, `edgeopa` |
| `10-install-gloo-edge.sh` | Hook: the `gloo-edge` product with the extauth sidecar, plus a values file: rate limit and discovery off, ClusterIP service, JSON access log of every request |
| `20-backend.yaml` | `edgeopa-echo` (returns `edgeopa-canary-ok`), its Upstream, and the `edgeopa-client` curl pod |
| `30-opa-policy.yaml` | Rego: per-path-prefix CIDR allowlist on the first `X-Forwarded-For` entry; `/slow` burns CPU on purpose |
| `40-authconfig.yaml` | `opaAuth`, query `data.edgeopa.allow == true` |
| `50-virtualservice.yaml` | `edgeopa.test`, every route through the AuthConfig |
| `helpers/lib.sh` | `req`, `authz_count`, `log_line` for tests and hand use |

## Tests

| Test | Asserts |
|---|---|
| `05-preflight` | Extauth is a container in the gateway-proxy pod; Settings point at `extauth-sidecar`; AuthConfig and VirtualService Accepted. Prints container resources and Envoy's worker thread count |
| `10-allowed` | 203.0.113.7 on `/app` → 200 with the canary; `ext_authz.ok` +1 |
| `20-denied` | 192.0.2.50 on `/app` → 403, `ext_authz_denied`; `ext_authz.denied` +1. Control: the same IP on `/public` → 200 |
| `30-timeout-is-403` | `/slow` (allowed for everyone) → 403 at the 200 ms timeout, `ext_authz_error`; `ext_authz.error` +1 |
| `40-stats` | One allow, one deny and one timeout move `ok`, `denied` and `error` by exactly one each |

## Findings

1. **A slow extauth answers 403, and the access log tells it from a denial.** Measured here:
   denial `response_code_details=ext_authz_denied`, about 1 ms; timeout `ext_authz_error`, 200 ms.
   Both carry response flag `UAEX`, so `response_flags` can't separate them. Counters:
   `cluster.<upstream>.ext_authz.{ok,denied,error}` (also `http.http.ext_authz.*`).
2. **`standaloneDeployment` wins over `envoySidecar`.** The chart defaults
   `standaloneDeployment: true`, and the Settings template picks the standalone `extauth`
   Upstream before the sidecar. A sidecar install needs both set (source: gloo-ee 1.21.1
   `_helpers.tpl`, `gloo.extraSpecs`).
3. **Default install: no resources on the extauth container.** Nothing is rendered unless
   `global.extensions.extAuth.deployment.resources` is set. With no CPU request, the container
   gets the lowest CPU weight under node contention, and an HPA using pod CPU utilization can't
   compute a value.
4. **Envoy ignores the CPU limit when sizing worker threads.** 16 threads on a 1-CPU limit
   here: it uses the node's core count. On large nodes that means many threads sharing one
   CPU's worth of quota.
5. **Extauth logs one INFO line per request** (`incomingMetadata ...`), and on every config
   update it logs the whole AuthConfig at INFO, Rego source included. `LOG_LEVEL=warn` removes
   both.
6. **Log level can matter for CPU at debug.** At debug, extauth attaches an OPA trace to every
   evaluation (`ext-auth-service` `pkg/config/opa/config.go`, `Decide`). `DEBUG_MODE` forces
   debug and overrides `LOG_LEVEL`.
7. **`fastInputConversion` drops `input.check_request`.** The fast path builds only
   `http_request` and `state`, so a policy reading `input.check_request...` breaks when it's
   turned on (`ext-auth-service` `pkg/config/opa/input.go`).
8. **No backlog without a CPU limit.** 40 parallel `/slow` requests, then 10 allowed requests:
   all 10 stayed 200 in a few ms. Extauth, unlimited, had 16 cores to absorb it. A backlog
   test needs an extauth CPU limit or real contention (phase 2).

## Phase 2 (planned)

Load experiments with an in-cluster load generator. Extauth CPU and latency against allowlist
size; extauth CPU limit and no request; whether timed-out evaluations keep running (OPA is
evaluated with a background context, so they probably do); `fastInputConversion` on and off;
log level `info` against `warn` against `debug`; an HPA on gateway-proxy.

## Gotchas

- **Helm null.** An empty `deployment:` key in a values file is YAML null, and Helm deletes the
  chart default for it, extauth image included. The hook renders `extAuth:` and `deployment:`
  only when they have keys.
- **Keep Redis with the extauth sidecar.** The extauth container reads `REDIS_PASSWORD` from the
  `redis` Secret even with rate limiting off. `redis.disabled: true` removes the Secret, and the
  new gateway-proxy pod sticks in `CreateContainerConfigError` until Helm times out.
- **Access log lag.** Envoy flushes the file access log a few seconds after the request.
  `log_line` polls for up to 20 s.
- **X-Forwarded-For.** Envoy doesn't append to the client's XFF here (`use_remote_address` is
  off), so the policy sees exactly what the test sent, as it would behind a cloud LB.
