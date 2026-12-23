# gloo-edge-kgateway-side-by-side — Gloo Edge and kgateway on one cluster, a tenant moved by host

Gloo Edge Enterprise (classic, extauth sidecar, rate limiter, Istio sidecar certificates) and
enterprise kgateway (Istio auto mTLS) serve one STRICT-mTLS backend side by side. Tenant A stays
on Gloo Edge, tenant B has moved to kgateway, and tenant C is mid-move on both. Tests check
routing, mesh identity, that neither controller writes the other's objects, a move in both
directions, and the one CRD both products share. Needs `GLOO_GATEWAY_LICENSE_KEY` in `.env`.

```bash
ISTIO_VERSION=1.28.10 solomog kgateway:with-istio CLUSTER=geopa ISTIO_EDITION=community KGATEWAY_HA=true
solomog apply test BUNDLE=gloo-edge-kgateway-side-by-side CLUSTER=geopa
CONTEXT=vcluster-docker_geopa bash bundles/gloo-edge-kgateway-side-by-side/helpers/move-tenant.sh tenant-a to-kgateway
```

Status, tests, findings, cleanup: [docs/details.md](docs/details.md).
