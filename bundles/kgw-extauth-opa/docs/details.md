# kgw-extauth-opa: details

The kgateway counterpart of [gloo-edge-extauth-opa](../../gloo-edge-extauth-opa/): the same Rego
allowlist and the same two kinds of 403, on the Kubernetes Gateway API, plus global rate limiting
and the production shape for the proxy and its extensions.

## Status

| | |
|---|---|
| Covers | Shared extauth and rate limiter shaped by a GatewayClass's `EnterpriseKgatewayParameters`; a Gateway with an HPA and PDB; an `opaAuth` AuthConfig with Rego from a ConfigMap; a per-client global rate limit; a JSON access log through `ListenerPolicy`; the ext_authz counters |
| Needs | Enterprise kgateway (`solomog kgateway`, ideally with `KGATEWAY_HA=true`) and metrics-server (`solomog metrics-server`) for the HPA. No external services, no license beyond the one `solomog kgateway` uses |
| Versions | `KGATEWAY_VERSION` from `versions.env`: **2.3.13**. Gateway API 1.6.1. Extauth reports OPA v1.20.1. Kubernetes 1.36.5 (vind) |
| Clash-safe | Namespace `kgwopa`, GatewayClass `kgwopa`, and `kgwopa-*` extension Deployments in `kgateway-system`. Coexists with other kgateway Gateways, which keep the default class's extensions |
| Verified | 2026-12-22 on vind `kgw` (arm64, 16-core Docker VM), kgateway 2.3.13 with `KGATEWAY_HA=true`: **7/7**. Same day with open-source Istio 1.27.9 sidecar and kgateway auto mTLS (`kgateway:with-istio`): **8/8** |

## Files

| File | Does |
|---|---|
| `01-namespaces.yaml` | Namespace `kgwopa` |
| `05-check-kgateway.sh` | Hook: stops with the install command if enterprise kgateway is missing; notes a missing metrics-server |
| `10-gatewayclass.yaml` | `EnterpriseKgatewayParameters` `kgwopa-extensions` in `kgateway-system` (extauth and rate limiter: 2 replicas, CPU requests, PDBs) and GatewayClass `kgwopa` that references it |
| `20-backend.yaml` | Echo backend returning `kgwopa-canary-ok`, and a curl client pod |
| `30-gateway.yaml` | Proxy `EnterpriseKgatewayParameters` (HPA 2–4 on CPU, PDB, requests and a 2-CPU limit, topology spread), Gateway `kgwopa`, and the `ListenerPolicy` JSON access log |
| `35-mesh-sidecar.sh` | Hook: on an Istio auto-mTLS cluster, copies the sidecar settings from `GatewayParameters/istio-mesh` onto `kgwopa-proxy`; does nothing elsewhere |
| `40-opa-policy.yaml` | Rego: per-path CIDR allowlist on the first `X-Forwarded-For` entry; `/slow` burns CPU on purpose |
| `50-extauth.yaml` | AuthConfig (`extauth.solo.io/v1`) and the `EnterpriseKgatewayTrafficPolicy` that attaches it to the Gateway |
| `60-routes.yaml` | HTTPRoutes for `/app`, `/public`, `/slow`, and `/limited`, host `kgwopa.test` |
| `70-ratelimit.yaml` | RateLimitConfig: 5 a minute per `X-Kgwopa-Client` value, and the policy that attaches it to the `/limited` route |
| `helpers/lib.sh` | `req`, `wait_code`, `authz_count`, `log_line` for tests and by-hand use |

## Tests

| Test | Shows |
|---|---|
| `05-preflight` | kgateway version; class, Gateway, policies, and RateLimitConfig accepted; extensions ready |
| `10-allowed` | Allowlisted clients get the canary through `/app`; anyone gets `/public`; the log says `via_upstream` |
| `20-denied` | A client outside the allowlist: 403 in about 1 ms, `ext_authz_denied`, `ext_authz.denied` +1 |
| `30-timeout-is-403` | `/slow`: 403 at 200 ms, `ext_authz_error`, `ext_authz.error` +1. Both 403 kinds have response flag `UAEX` |
| `40-stats` | One allow, one denial, one timeout move `ok`, `denied`, and `error` by exactly one each |
| `50-ratelimit` | A fresh client key gets 5 × 200, then 429; requests without the header aren't counted |
| `60-extensions-shape` | Extauth and rate limiter at 2 replicas with CPU requests and PDBs; proxy HPA 2–4 and PDB |
| `65-mesh-sidecar` | On an Istio auto-mTLS cluster: every proxy runs `istio-proxy` and `sds`, ready, on istiod's version and cluster ID. Skips elsewhere |

## Findings and gotchas

- **Shared extensions belong to the GatewayClass.** Extauth, the rate limiter, ext-cache (Redis),
  and the WAF server run once per GatewayClass in `kgateway-system`, named `<extension>-<class>`.
  They take settings only from the parameters the GatewayClass references. The same
  `sharedExtensions` block on a Gateway's own `infrastructure.parametersRef` is ignored without
  an error.
- **The chart can't shape the default class's extensions.** The Helm value
  `gatewayClassParametersRefs` takes only the open-source `GatewayParameters` kind. Pointing it at
  an `EnterpriseKgatewayParameters` broke reconcile for every Gateway in the class ("could not
  retrieve GatewayParameters"). Use a dedicated GatewayClass, as this bundle does.
- **Class and Gateway parameters combine.** The class sets the extensions; the Gateway's own
  parameters still set its proxy HPA, PDB, and resources.
- **With an HPA set, a reconcile doesn't reset replicas.** The deployer's server-side apply
  doesn't own `replicas` then, so a scaled-out proxy stays scaled out.
- **Timeouts and failure modes match Gloo Edge.** The ext_authz timeout is 200 ms and a timeout
  answers 403; extauth fails closed. Rate limiting fails open. To change either, define a
  `GatewayExtension` (`extAuth.grpcService.requestTimeout`, `statusOnError`, `failOpen`;
  `rateLimit.failOpen`, `timeout`) and reference it with `extensionRef`.
- **Warm-up after apply.** New extauth replicas deny allowed requests for a few seconds after an
  AuthConfig lands, and the first `/limited` requests can pass unlimited while the rate limiter
  loads its config. `10-allowed` and `50-ratelimit` poll for that.
- **`X-Forwarded-For`.** The proxy runs `use_remote_address: true` with no trusted hops, so it
  appends its peer: `client,podIP`. The Rego reads the first entry. Set `ListenerPolicy`
  `httpSettings.xffNumTrustedHops` to match the load balancers in front in production.
- **Envoy workers follow the CPU limit.** kgateway 2.3.9 and later size Envoy's worker threads to
  the container's CPU limit (2 here). Set `envoyContainer.env`
  `ENVOY_CGROUP_CPU_DETECTION=false`, or `extraArgs` `--concurrency`, to override it.
- **Istio auto mTLS reaches every class.** With `KGW_ENABLE_ISTIO_AUTO_MTLS` on, the controller
  adds `istio-proxy` and `sds` to this Gateway's proxies too. solomog sets the sidecar's image,
  cluster ID, and mesh ID only for the default class, so `35-mesh-sidecar.sh` copies them here.
  Without them, istiod rejects the sidecar ("client claims to be in cluster Kubernetes"), the new
  proxy pods never become ready, and the rollout stalls while the old pods keep serving. Extauth
  and the rate limiter stay outside the mesh and keep working.
- **ext-cache is one pod with no PDB.** For production, point `ratelimiter.redis.address` at a
  managed Redis.

## Cleanup

Deleting GatewayClass `kgwopa` makes the controller remove the `kgwopa` extension Deployments and
Services after about a minute, but it leaves their PodDisruptionBudgets behind (no owner
reference). Delete them by label:

```bash
kubectl --context vcluster-docker_kgw delete namespace kgwopa
kubectl --context vcluster-docker_kgw delete gatewayclass kgwopa
kubectl --context vcluster-docker_kgw -n kgateway-system delete enterprisekgatewayparameters kgwopa-extensions
kubectl --context vcluster-docker_kgw -n kgateway-system delete pdb -l gateway.solo.io/gatewayclass=kgwopa
```

## Naming

Every identifier is `kgwopa` (kgateway + OPA). Paths and addresses are synthetic: host
`kgwopa.test`, documentation ranges from RFC 5737.
