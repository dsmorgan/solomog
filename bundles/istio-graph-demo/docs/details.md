# istio-graph-demo: details

## Status

| | |
|---|---|
| Covers | Istio Gateway and VirtualService routing, mesh-internal routing, subsets, ServiceEntry, namespace and workload policies, a Gateway API Gateway of class `istio` |
| Needs | istiod in sidecar mode, Gateway API CRDs |
| Versions | Istio 1.28.10, Gateway API 1.6.1 |
| Verified | 6/6 on vind `geopa`, 2026-12-23 |

## What connects to what

| Path | Objects |
|---|---|
| From outside, Istio API | Gateway `public` → VirtualService `shop` → 80% `v1`, 20% `v2` of DestinationRule `catalog` → Service `catalog`; everything else → Service `web` |
| From outside, Gateway API | Gateway `api` → HTTPRoute `catalog` → Service `catalog` |
| Between sidecars | VirtualService `catalog-beta` → DestinationRule `catalog` → Service `catalog` |
| To an outside host | DestinationRule `rates` → ServiceEntry `rates` |

| Policy | Covers |
|---|---|
| PeerAuthentication `strict` | Namespace `istiodemo-shop`: plaintext is refused |
| AuthorizationPolicy `catalog-callers` | Pods labelled `app: catalog`: the gateways, and `GET` from the client |

## Tests

| Test | Asserts |
|---|---|
| `05-preflight` | Every Deployment is available, every shop pod has a sidecar, Gateway `api` is programmed |
| `10-gateway-split` | 60 requests reach both catalog versions, `v1` more often; other paths reach `web` |
| `20-mesh-route` | `x-beta: true` goes to `v2`, other requests to `v1` |
| `30-policies` | Plaintext is refused, `GET` is allowed, `POST` is a 403 on `catalog` but not on `web` |
| `40-gateway-api` | The HTTPRoute reaches `catalog`; a path with no rule is a 404 |
| `50-service-entry` | A sidecar reaches the outside host by name |

## Sharing a cluster

- `exportTo` keeps every VirtualService, DestinationRule, and ServiceEntry inside the namespaces that use it.
- Nothing is created in `istio-system`, and no policy covers the whole mesh.
- The Istio Gateway selects pods by `istio: istiodemo-ingress`. A Gateway selector matches pods in every namespace, so a common
  label such as `istio: ingressgateway` would also configure someone else's gateway.
- Neither gateway takes a load balancer address.

## Remove it

```bash
kubectl --context "$CONTEXT" delete ns istiodemo-gw istiodemo-shop istiodemo-partner
```
