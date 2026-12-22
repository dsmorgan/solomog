# kgw-ratelimit-redis: details

Global rate limiting on kgateway with the counters in a Redis you run, not the ext-cache Redis
the chart deploys. The bundle's Redis stands in for a managed one: TLS only, a password, no
client certificates, the same as ElastiCache with in-transit encryption and an AUTH token.

## Status

| | |
|---|---|
| Covers | `sharedExtensions.ratelimiter.redis` on a GatewayClass's `EnterpriseKgatewayParameters`: address, `socketType: tls`, `auth.secretRef`, `certs.caCertSecretRef`; ext-cache off; a per-client `RateLimitConfig`; Envoy's rate-limit counters; fail-open with Redis down |
| Needs | Enterprise kgateway (`solomog kgateway`, ideally with `KGATEWAY_HA=true`). `openssl` and `jq` on the machine running apply. No external services |
| Versions | `KGATEWAY_VERSION` from `versions.env`: **2.3.13**; the rate limiter reports 0.22.8. Redis `7.0.15-alpine` (latest 7.0 patch). Kubernetes 1.36.5 (vind) |
| Clash-safe | Namespace `kgwrl`, GatewayClass `kgwrl`, `rate-limiter-kgwrl` and Secrets `kgwrl-redis-auth` and `kgwrl-redis-ca` in `kgateway-system`. Coexists with other kgateway Gateways and bundles |
| Verified | 2026-12-22 on vind `kgw` (arm64), kgateway 2.3.13 with `KGATEWAY_HA=true`, open-source Istio 1.28.10 and kgateway auto mTLS: **6/6** |

## Files

| File | Does |
|---|---|
| `01-namespaces.yaml` | Namespace `kgwrl` |
| `05-check-kgateway.sh` | Hook: stops with the install command if enterprise kgateway is missing |
| `10-redis.sh` | Hook: creates, once, a throwaway CA and server certificate and a random password; runs Redis 7.0 TLS-only with that password and no persistence; copies the password and the CA (not the server key) into `kgateway-system` for the rate limiter |
| `20-gatewayclass.yaml` | `EnterpriseKgatewayParameters` `kgwrl-extensions` (rate limiter: 2 replicas, requests, PDB, external Redis; ext-cache, extauth, and WAF off) and GatewayClass `kgwrl` |
| `30-gateway.yaml` | Proxy parameters, Gateway `kgwrl`, an echo backend returning `kgwrl-canary-ok`, and a curl client pod |
| `35-mesh-sidecar.sh` | Hook: on an Istio auto-mTLS cluster, copies the sidecar settings from `GatewayParameters/istio-mesh` onto `kgwrl-proxy`; does nothing elsewhere |
| `40-ratelimit.yaml` | RateLimitConfig: 5 a minute per `X-Kgwrl-Client` value; HTTPRoute `kgwrl.test`; the policy that attaches the limit to the route |
| `helpers/lib.sh` | `code_of`, `redis` (`redis-cli` over TLS in the Redis pod), `redis_key`, `rl_count`, `wait_enforced` for tests and by-hand use |

## Tests

| Test | Shows |
|---|---|
| `05-preflight` | kgateway version; class, Gateway, policy, and RateLimitConfig accepted; Redis answers `PONG` over TLS; `rate-limiter-kgwrl` ready and logging `Using TLS for Redis connection` |
| `10-limit` | A fresh client key gets 5 × 200, then 429; requests without the header aren't counted |
| `20-counter-in-redis` | 3 requests leave that key in Redis at 3 with a TTL of at most 60 s. A counter set to 5 directly in Redis makes the next request a 429 |
| `30-survives-restart` | Use up a key, restart both rate-limiter replicas, wait for the old pods to go: the next request is still 429 |
| `40-redis-down-fails-open` | Redis scaled to 0: 7 × 200 for one key, and Envoy's `ratelimit.error` and `ratelimit.failure_mode_allowed` each +7. Restores Redis and waits for the limit to return |
| `65-mesh-sidecar` | On an Istio auto-mTLS cluster: the proxy runs `istio-proxy` and `sds`, ready, on istiod's version and cluster ID. Skips elsewhere |

`30` waits for a fresh one-minute window first, so a full run takes about a minute.

## Findings and gotchas

- **Redis Secrets must be in `kgateway-system`.** The rate limiter's `auth.secretRef` and
  `certs.caCertSecretRef` take a `namespace`, but any namespace other than the extension's own is
  refused. The only sign is in the kgateway controller log, repeated on every reconcile: `failed
  to get helm values ... cross-namespace Secret references are not supported; the Secret must live
  in the extension deployment namespace "kgateway-system" or omit namespace`. The GatewayClass
  still says Accepted and the traffic policy still says Attached, but no `rate-limiter-<class>`
  Deployment appears, and because rate limiting fails open, traffic flows unlimited. Put the
  Secrets in `kgateway-system` and leave out `namespace`.
- **The counter counts every request, including the ones it rejects.** After 7 requests for one
  key the Redis value is 7, not 5. Keys look like
  `tree|solo.io|generic_key^<namespace>.<RateLimitConfig>|<descriptor>^<value>|<window start>`, with
  the window aligned to the wall-clock minute and a TTL of one unit.
- **Redis down fails open, with a trace in Envoy.** The rate limiter's dial outlasts Envoy's
  rate-limit timeout, so Envoy counts an error and lets the request through:
  `cluster.<backend>.ratelimit.error` and `ratelimit.failure_mode_allowed` both move. Alert on
  `failure_mode_allowed`: a non-zero rate means the limit isn't being enforced. The rate limiter
  logs `rate-limit request cancelled before Redis pipeline completed` and, from the Redis client,
  `failed to dial after 5 attempts`. To fail closed instead, define a `GatewayExtension` with
  `rateLimit.failOpen: false` and reference it with `extensionRef`.
- **Counters survive the rate limiter, not Redis.** A rolling restart of the rate limiter keeps
  every count. This Redis keeps nothing on disk, so restarting it starts every counter from 0;
  for one-minute windows that costs at most one window of extra allowance.
- **Warm-up after apply.** The first requests after a new rate limiter starts can pass unlimited
  while it loads its config. `10-limit` and `40` poll for enforcement.
- **Managed Redis variants, not tested here.** For ElastiCache with IAM authentication,
  `redis.auth.aws` (`clusterName` or `serverlessCacheName`, `region`, `userName`) replaces
  `secretRef`. For cluster-mode Redis, set `redis.clustered: true`. A Redis with a public CA
  certificate needs no `certs` block.
- **TLS only.** The bundle's Redis listens on TLS alone (`--port 0`), so a rate limiter that
  connects in plain text fails to connect rather than silently working.

## Cleanup

Deleting GatewayClass `kgwrl` makes the controller remove `rate-limiter-kgwrl` after about a
minute, but it leaves the PodDisruptionBudget behind. Delete it by label, and delete the Secret
copies in `kgateway-system`:

```bash
kubectl --context vcluster-docker_kgw delete namespace kgwrl
kubectl --context vcluster-docker_kgw delete gatewayclass kgwrl
kubectl --context vcluster-docker_kgw -n kgateway-system delete enterprisekgatewayparameters kgwrl-extensions
kubectl --context vcluster-docker_kgw -n kgateway-system delete secret -l solomog.io/bundle=kgw-ratelimit-redis
kubectl --context vcluster-docker_kgw -n kgateway-system delete pdb -l gateway.solo.io/gatewayclass=kgwrl
```

## Naming

Every identifier is `kgwrl` (kgateway rate limit). The host is the synthetic `kgwrl.test`.
