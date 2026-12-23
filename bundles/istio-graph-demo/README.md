# istio-graph-demo — a small mesh with one of each routing and policy object

Three `istiodemo-` namespaces with an Istio Gateway, a weighted VirtualService, a VirtualService
for traffic inside the mesh, DestinationRules, a ServiceEntry, STRICT mTLS, an AuthorizationPolicy,
and a Gateway API Gateway of class `istio`. It gives `solomog graph` something to draw, and the tests
check that each object does what the graph says. Needs istiod in sidecar mode.

```bash
solomog apply test BUNDLE=istio-graph-demo CLUSTER=geopa
solomog graph CLUSTER=geopa
```

What connects to what, and why nothing leaks into the rest of the mesh: [docs/details.md](docs/details.md).
