# gloo-edge-kgateway-delegation — VirtualService → RouteTable delegation, rebuilt with HTTPRoutes

The same tenant routing on Gloo Edge and kgateway, side by side: each tenant's host delegates one
prefix to its own child and a shared prefix to `inf-global`, a child that every tenant uses. Tests
check that both gateways answer alike, and show what differs: a missing child, and one child under
more than 32 parents. Needs both gateways first (bundle `gloo-edge-kgateway-side-by-side`).

```bash
solomog apply test BUNDLE=gloo-edge-kgateway-delegation CLUSTER=geopa
# 515 tenants on one shared child: edge, flat (direct parents) or tree (middle routes)
CONTEXT=vcluster-docker_geopa bash bundles/gloo-edge-kgateway-delegation/helpers/scale.sh tree 515
```

Mapping table, tests, findings, scale results: [docs/details.md](docs/details.md).
