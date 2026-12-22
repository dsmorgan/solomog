# kgw-ratelimit-redis — kgateway rate limiter on an external TLS Redis

Solo Enterprise for kgateway with a dedicated GatewayClass whose rate limiter keeps its counters
in an external Redis over TLS with a password, the shape of a managed Redis such as ElastiCache.
The class's own ext-cache Redis is off. The tests show the limit, the counters in that Redis,
counts that survive a rate-limiter restart, and fail-open when Redis is down. Needs enterprise
kgateway on the cluster; the bundle runs its own Redis 7.0 in namespace `kgwrl`.

```bash
solomog vind:create CLUSTER=kgw
solomog kgateway CLUSTER=kgw KGATEWAY_HA=true
solomog apply BUNDLE=kgw-ratelimit-redis CLUSTER=kgw
solomog test BUNDLE=kgw-ratelimit-redis CLUSTER=kgw
```

Status, tests, gotchas, cleanup: [docs/details.md](docs/details.md).
