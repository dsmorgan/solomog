# gateway-api-upgrade-v06 — upgrade Gateway API from v0.x to 1.6 without losing objects

Installs a 2022-era Gateway API (v0.6.0-rc1 by default, with its admission webhook) and objects
written at v1beta1 and v1alpha2, then upgrades to 1.6.1 with a reusable procedure: storage
migration for versions 1.x dropped, the old webhook removed, a server-side apply, and
`storedVersions` trimmed. A plain apply of 1.6.1 fails part-way over v0.6. Needs a cluster with
no Gateway API CRDs; it installs no gateway.

```bash
solomog vind:create CLUSTER=gwup
solomog apply BUNDLE=gateway-api-upgrade-v06 CLUSTER=gwup
solomog test BUNDLE=gateway-api-upgrade-v06 CLUSTER=gwup
CONTEXT=<kube-context> bash bundles/gateway-api-upgrade-v06/helpers/upgrade-gateway-api.sh 1.6.1   # any cluster
```

Status, steps, findings, reset: [docs/details.md](docs/details.md).
