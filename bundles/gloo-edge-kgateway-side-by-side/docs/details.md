# gloo-edge-kgateway-side-by-side: details

## Status

| | |
|---|---|
| Covers | Gloo Edge and enterprise kgateway on one cluster in an Istio sidecar mesh; per-tenant cutover by host; controller isolation; the shared RateLimitConfig CRD |
| Needs | Istio (sidecar) and enterprise kgateway with auto mTLS first (`solomog kgateway:with-istio`); `GLOO_GATEWAY_LICENSE_KEY` |
| Versions | Gloo Edge 1.22.9, kgateway 2.3.13, community Istio 1.28.10, Gateway API 1.6.1 |
| Verified | 6/6 on vind `geopa`, 2026-12-23, including apply and test in one run |

## Layout

| File | What it does |
|---|---|
| `01-namespaces.yaml` | `sbs-backend` (sidecar-injected), `sbs-edge`, `sbs-gw`, `sbs-client` |
| `05-check-prereqs.sh` | Fails early without istiod, the `enterprise-kgateway` class, or `GatewayParameters/istio-mesh` |
| `10-install-gloo-edge.sh` | Re-syncs Gloo Edge through the `gloo-edge-extauth-opa` hook with `GLOO_EDGE_ISTIO=true` and `EDGEOPA_RATE_LIMIT=true` (override with `EDGEOPA_RATE_LIMIT=false`) |
| `20-backend.yaml` | go-httpbin, `PeerAuthentication` STRICT, the ReferenceGrant for kgateway's routes, the curl client |
| `30-gloo-edge.yaml` | Upstream and VirtualServices for tenant A and tenant C |
| `40-kgateway.yaml` | Gateway `sbs` (default class) and HTTPRoutes for tenant B and tenant C |
| `helpers/move-tenant.sh` | Moves a tenant: `to-kgateway`, `to-edge`, or `both` |

Each gateway adds `X-Sbs-Gateway` to the request, and the backend's sidecar adds
`X-Forwarded-Client-Cert` with the caller's SPIFFE ID, so `/headers` shows which gateway routed
a request and which mesh identity reached the backend.

## Tests

| Test | Asserts |
|---|---|
| `05-preflight` | Both proxies run `istio-proxy` and `sds`, ready, on istiod's version and cluster ID; Gateway Programmed, routes and VirtualServices Accepted |
| `10-tenant-routing` | The 2 × 3 matrix: each tenant 200 where it's routed (with that gateway's marker), 404 elsewhere |
| `20-mesh-identity` | Gloo Edge reaches the backend as `ns/gloo-system/sa/gateway-proxy`, kgateway as `ns/sbs-gw/sa/sbs`; plaintext straight to the backend fails |
| `30-hands-off` | Field managers: no kgateway manager on Gloo Edge objects, no `gloo` on kgateway objects; route status only from `solo.io/enterprise-kgateway`; no resourceVersion change over 20 s |
| `40-move-tenant` | A scratch tenant moves Edge → kgateway → Edge, checked at every step, then removed |
| `50-shared-ratelimitconfig` | Gloo Edge's webhook denies an unparseable RateLimitConfig in kgateway's namespace; a valid one is ACCEPTED. Retries through the post-sync fail-open window and reports it |

## Findings

1. **kgateway's CRD chart can't install over Gloo Edge Enterprise.** Gloo Edge installs
   `ratelimitconfigs.ratelimit.solo.io` from its chart's `crds/` directory, with no Helm
   ownership. `enterprise-kgateway-crds` templates the same CRD, and Helm refuses:
   `CustomResourceDefinition "ratelimitconfigs.ratelimit.solo.io" ... exists and cannot be imported into the current release: invalid ownership metadata`.
   The schemas match (`x-kubernetes-preserve-unknown-fields`, status subresource; only short
   names and categories differ), so install kgateway's CRD chart with `installRateLimitCRDs: false`.
   solomog does that by itself: the kgateway module skips any shared CRD that another owner
   holds and prints a presync note. Don't adopt the CRD into `kgateway-crds` instead: uninstalling
   that release would then delete the CRD and every Gloo Edge RateLimitConfig with it.
2. **Five resource names collide**, and a bare name resolves to Gloo Edge's group:
   `authconfigs` → `enterprise.gloo.solo.io`, `gatewayparameters` and `directresponses` →
   `gateway.gloo.solo.io`, `virtualservices` → `gateway.solo.io` (also Istio's), `gateways` →
   `gateway.networking.k8s.io` (also Gloo Edge's and Istio's). `kubectl get gatewayparameters
   istio-mesh -n kgateway-system` returns NotFound on such a cluster. Use full names
   (`authconfigs.extauth.solo.io`, `gatewayparameters.gateway.kgateway.dev`) in scripts and runbooks.
3. **Gloo Edge's mesh integration needs `istioIntegration.enabled`.** With only
   `enableAutoMtls`, gloo logs "Istio integration must be enabled to use auto mTLS" on every
   translation and sends plaintext; STRICT backends answer 503 `connection termination`.
   `GLOO_EDGE_ISTIO=true` sets both, plus the sidecar image, cluster ID and mesh ID from istiod
   (chart defaults are proxyv2 1.22.0, cluster `Kubernetes`, mesh `cluster.local`). The mesh ID
   is under `defaultConfig.meshId` in the mesh config.
4. **The controllers stay out of each other's objects.** Gloo Edge (manager `gloo`) writes only
   VirtualServices and Upstreams; kgateway (`solo.io/enterprise-kgateway`, and `gloo-gateway` for
   status, its own name even with no Gloo Edge installed) writes only Gateway API objects and its
   proxy Deployment. Gloo Edge 1.22 classic creates no GatewayClass. istiod (`pilot-discovery`)
   claims an empty status on every HTTPRoute, on clusters without Gloo Edge too; it writes no
   parents. Community Istio adds its own `istio` GatewayClass.
5. **Both products write status on every RateLimitConfig.** With either controller stopped,
   the other still updated `status.observedGeneration` on RateLimitConfigs in both namespaces,
   in the same shape (`{observedGeneration, state}`) and under the same field manager,
   `executable`. Last writer wins. They agreed on everything tried, with no write loop, but a
   RateLimitConfig one product rejects can show ACCEPTED from the other.
6. **Gloo Edge's webhook validates every RateLimitConfig on the cluster**, kgateway's included
   (`gloo.gloo-system.svc`: virtualservices, routetables, gateways, upstreams,
   ratelimitconfigs, cluster-wide, `failurePolicy: Ignore`). It denied an unparseable one in
   kgateway's namespace even with `validation.alwaysAccept: true`, so the error a kgateway user
   sees names Gloo Edge. Every RateLimitConfig write also runs a Gloo Edge validation pass.
7. **Every Helm sync of Gloo Edge opens a fail-open window of about a minute.** The
   `gateway-certgen` hook issues a new CA and certificate; gloo serves the old certificate until
   the mounted Secret refreshes (76 s measured), and the API server admits writes unvalidated
   (`apiserver_admission_webhook_fail_open_count{name="gloo.gloo-system.svc"}` rose by 5 during one
   apply). This isn't caused by kgateway, but a cutover upgrades Gloo Edge, and anything written
   in that window, by people or by a route converter, skips validation.
8. **Rate limiting through Gloo Edge works from the shared CRD**: a RateLimitConfig in
   `sbs-edge` referenced by tenant A gave five 200s, then 429.

## Cleanup

```bash
k=vcluster-docker_<cluster>
kubectl --context $k delete ns sbs-backend sbs-edge sbs-gw sbs-client
```

Gloo Edge stays installed with Istio and the rate limiter; re-apply the bundle that installed
it without those knobs to drop them.

## Naming

Public bundle: no customer names. Prefix `sbs` (side by side); hosts `tenant-*.sbs.test`.
