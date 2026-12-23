# gloo-edge-kgateway-delegation: details

## Status

| | |
|---|---|
| Covers | VirtualService → RouteTable delegation rebuilt as HTTPRoute → HTTPRoute, one child shared by every tenant, policy inheritance, cost at 515 tenants |
| Needs | Gloo Edge and enterprise kgateway on one cluster (bundle `gloo-edge-kgateway-side-by-side`) |
| Versions | Gloo Edge 1.22.9, kgateway 2.3.13, Gateway API 1.6.1 |
| Verified | 5/5 on vind `geopa`, 2026-12-23 |

## Mapping

| Gloo Edge | kgateway |
|---|---|
| VirtualService with a domain | Parent HTTPRoute with a hostname, attached to the Gateway |
| `delegateAction.selector.labels` | `backendRefs: [{group: delegation.kgateway.dev, kind: label, name: <value>}]` |
| `selector.namespaces: ["*"]` | `namespace: all` on that backendRef |
| `delegateAction.ref` | `backendRefs: [{group: gateway.networking.k8s.io, kind: HTTPRoute, name, namespace}]` |
| RouteTable | Child HTTPRoute labelled `delegation.kgateway.dev/label: <value>`, with no `parentRefs` or `hostnames` |
| Route `options` on the delegating route | EnterpriseKgatewayTrafficPolicy on the parent, with `sectionName` naming the rule |
| Route `options` in the RouteTable | EnterpriseKgatewayTrafficPolicy on the child |

Child paths are full paths and must sit under the parent's prefix, as on Gloo Edge.

## Tests

| Test | Asserts |
|---|---|
| `05-preflight` | Gateway Programmed; every route, VirtualService, and RouteTable accepted |
| `10-same-routing` | 5 paths × 2 tenants × 2 gateways: same status, same matched child, same timeout |
| `20-missing-child` | Gloo Edge 404, kgateway 500 with `ResolvedRefs=False`; the tenant's shared route still works on both |
| `30-parent-limit` | 40 parents on one child: traffic works, status freezes and misreports a break; middle routes fix it |
| `40-policy-priority` | The child's policy wins by default; the `kgateway.dev/` annotation makes the parent win; the `delegation.kgateway.dev/` spelling does nothing |

## Findings

1. **A child with more than 32 parents loses its status, not its traffic.** kgateway writes one
   `status.parents` entry on the child per parent route, and Gateway API caps that list at 32.
   Past the cap the API server refuses every status update:
   `HTTPRoute "infglobal" is invalid: [status.parents: Too many: 40: must have at most 32 items`.
   All 40 hosts answered 200, but when the child's backend was then broken, every tenant got 500
   while the child still said `ResolvedRefs=True`, with an old `observedGeneration`.
2. **Middle routes fix it.** Put a layer of child routes between the tenants and the shared
   child, each with at most 32 parents. One layer covers 32 × 32 = 1,024 tenants. A single parent
   with no hostname doesn't work: tenants that have their own routes get 404 from it.
3. **A missing child is 500 on kgateway and 404 on Gloo Edge.** kgateway follows Gateway API and
   reports `BackendNotFound` on the parent. Alerts on 5xx pick this up after a move.
4. **A parent's policy covers every rule**, the delegation to the shared child included. Gloo
   Edge's options sit on one route. Name the rule and set `sectionName` in the policy's
   `targetRefs` to get the same scope.
5. **Policies merge field by field, and the child wins.** To make the parent win, annotate the
   parent route `kgateway.dev/inherited-policy-priority: ShallowMergePreferParent`.
6. **Two spellings fail quietly.** The child label `delegation.kgateway.dev: <value>`, without
   `/label`, selects nothing: requests get 500 and the child gets no status. The annotation
   `delegation.kgateway.dev/inherited-policy-priority` is ignored.
7. **Delegation across namespaces needs no ReferenceGrant.** A child whose backend Service is in
   a different namespace still does; without one, 500 and `RefNotPermitted`.
8. **HTTPRoute is smaller than RouteTable.** Gateway API 1.6.1 allows 16 rules, 64 matches per
   rule, and 128 matches in total per HTTPRoute. Split larger RouteTables. Merging several
   children under one label wasn't tested.

## Scale

`helpers/scale.sh <layout> 515 3` on one vind node, one run per layout, 2026-12-23. The shared
child has 10 routes, so the proxy holds 5,150.

| | `edge` | `flat` | `tree` |
|---|---|---|---|
| Create 515 tenants | 9.3 s | 1.5 s | 1.9 s |
| Last tenant served after that | 2.2 s | 0.3 s | 0.2 s |
| Shared-child change reaches the last tenant | 0.4–1.8 s | 0.1–0.3 s | 0.1–0.2 s |
| Controller CPU per change, all replicas | 1.4 s | 3.7 s | 6.2 s |
| Controller anonymous memory, before → after | 121 → 289 MiB | 84 → 126 MiB | 128 → 134 MiB |
| Proxy route config | 1.1 MiB | 1.9 MiB | 1.9 MiB |
| Shared child's status | n/a | Stuck: 29 parents, generation 1 of 4 | Correct: 17 parents, generation 4 of 4 |

Read these as rough sizes:

- Gloo Edge runs one controller replica here and kgateway runs two, and both translate.
- The CPU window starts 8 s after creation, so it can include leftover status writes, and it
  includes idle work.
- Memory starts from whatever the previous run left, so compare the end values, not the growth.
- Route-only load: no auth, rate limit, or transformation on the tenants.

## Cleanup

```bash
k=vcluster-docker_<cluster>
kubectl --context $k delete ns dlg-gw dlg-shared dlg-tenant-a dlg-tenant-b dlg-client
```

## Naming

Public bundle: no customer names. Prefix `dlg`; hosts `*.dlg.test`.
