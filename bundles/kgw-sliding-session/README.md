# kgw-sliding-session — sticky sessions with a sliding TTL on kgateway, no Wasm

A session cookie that keeps a client on one pod and expires after a period without requests,
which `sessionPersistence` can't do alone. Built two ways, with a header template in the proxy and
with a small ExtProc server in Go, on both kinds of stickiness: cookie hashing and
`sessionPersistence`. Needs a new vind cluster with the experimental Gateway API channel.

```bash
solomog vind:create CLUSTER=sess
KGATEWAY_GATEWAY_API_CHANNEL=experimental solomog kgateway CLUSTER=sess
solomog apply test BUNDLE=kgw-sliding-session CLUSTER=sess
CONTEXT=vcluster-docker_sess bash bundles/kgw-sliding-session/helpers/cost.sh   # CPU and latency
```

Which variant to use, tests, findings: [docs/details.md](docs/details.md).
