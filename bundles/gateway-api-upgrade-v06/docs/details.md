# gateway-api-upgrade-v06: details

Clusters that adopted Gateway API early still run a v0.x bundle. Kubernetes gateways built
on Gateway API 1.x (kgateway 2.3 needs 1.6) can't go on until the CRDs move, and the move isn't a
plain apply. This bundle rehearses it on a throwaway cluster and ships the procedure as
[`helpers/upgrade-gateway-api.sh`](../helpers/upgrade-gateway-api.sh), which runs against any
cluster.

## Status

| | |
|---|---|
| Covers | Gateway API v0.6.0-rc1 (and v0.5.1 with `GWUP_FROM`) to 1.6.1: the part-way failure, storage migration, the leftover v0.x webhook, served versions after the upgrade |
| Needs | A cluster with no Gateway API CRDs (`10-install-legacy.sh` installs nothing on any other). `curl`, `jq`, and `yq` where apply runs |
| Versions | From v0.6.0-rc1 (default) or v0.5.1; to `KGATEWAY_GATEWAY_API_VERSION` from `versions.env` (**1.6.1**), or `GWUP_TO`. Kubernetes 1.36.5 (vind) |
| Clash-safe | Namespaces `gwup-a`, `gwup-b`, GatewayClass `gwup-legacy`. Changes cluster-wide CRDs: don't apply to a cluster another gateway uses |
| Verified | 2026-12-22 on vind `geopa` (arm64, Gloo Edge 1.22.9 classic running alongside): **5/5** from v0.6.0-rc1 and **5/5** from v0.5.1; re-apply is a no-op |

## Files

| File | Does |
|---|---|
| `01-namespaces.yaml` | Namespaces `gwup-a`, `gwup-b` |
| `10-install-legacy.sh` | Hook: on a cluster with no Gateway API, `kubectl apply` (client-side) of `GWUP_FROM`'s `standard-install.yaml`, webhook and admission server included; probes the webhook and removes it if its server can't run |
| `20-legacy-objects.sh` | Hook: while v0.x is installed, a GatewayClass for a controller that isn't there, a Gateway, HTTPRoutes at v1beta1 and v1alpha2 across two namespaces, and a v1alpha2 ReferenceGrant (v0.6 and later) |
| `30-upgrade.sh` | Hook: runs `helpers/upgrade-gateway-api.sh` to the target |
| `helpers/upgrade-gateway-api.sh` | The procedure, for any cluster. Each step runs only when needed |
| `helpers/reset.sh` | Deletes every Gateway API CRD and the safe-upgrades policy to start over. Refuses while other Gateway API objects exist, unless `FORCE=1` |

## The procedure

`helpers/upgrade-gateway-api.sh <version>`, with `CONTEXT` set:

1. **Server dry run** of the target's `standard-install.yaml`. It prints the error a plain apply
   would hit.
2. **Remove the v0.x webhook**: ValidatingWebhookConfiguration `gateway-api-admission`, its
   ClusterRole and binding, and namespace `gateway-system`.
3. **Storage migration** for each CRD whose `status.storedVersions` names a version the target
   doesn't list. Set the installed CRD's storage version to one the target also lists, rewrite
   every object (`kubectl get -A -o json | kubectl replace -f -`) so it's stored there, and set
   `storedVersions` to that version alone. This is the Kubernetes procedure for
   [upgrading existing objects to a new stored version](https://kubernetes.io/docs/tasks/extend-kubernetes/custom-resources/custom-resource-definition-versioning/#upgrade-existing-objects-to-a-new-stored-version).
4. **Server-side apply** with `--force-conflicts`, taking over the `spec.versions` fields step 3
   patched.
5. **Trim**: rewrite again so each CRD stores only its storage version. Without it,
   `storedVersions` keeps `v1beta1`, and a later release that drops `v1beta1` hits step 3 again.

## Tests

| Test | Shows |
|---|---|
| `05-preflight` | Every Gateway API CRD at the target; the legacy objects exist, so the upgrade happened here |
| `10-stored-versions` | Each CRD's `storedVersions` is its storage version alone |
| `20-legacy-objects` | HTTPRoutes written at v1beta1 and v1alpha2, and the ReferenceGrant, read back at v1 with hostnames, parents, and grants intact |
| `30-old-webhook-gone` | No `gateway-api-admission` webhook or `gateway-system`; a v1 HTTPRoute passes a server dry run |
| `40-served-versions` | HTTPRoute is served at v1 and v1beta1, not v1alpha2 |

## Findings

- **A plain apply of 1.6.1 fails part-way over v0.6.0-rc1.** v0.6.0-rc1 stores ReferenceGrant at
  `v1alpha2`; 1.6.1 doesn't list `v1alpha2` for ReferenceGrant, HTTPRoute, Gateway, or
  GatewayClass. The API server refuses the CRD (`status.storedVersions[0]: Invalid value:
  "v1alpha2": missing from spec.versions`). The other nine CRDs upgrade, so the cluster is left
  with v1.6.1 CRDs, a v0.6.0-rc1 ReferenceGrant CRD, and 1.6.1's `safe-upgrades` admission policy.
  A cluster that started on v0.5 also stores HTTPRoute, Gateway, and GatewayClass at `v1alpha2`,
  and all four fail. A server dry run shows this without changing anything; solomog's
  `scripts/gateway-api-crds.sh` runs one first and stops.
- **The v0.x webhook survives the upgrade and still gates v1 writes.** It has
  `failurePolicy: Fail` and the default `matchPolicy: Equivalent`, so the API server converts v1
  Gateway, GatewayClass, and HTTPRoute writes and sends them to the old admission server. With
  that server down, creating a v1 HTTPRoute failed (`failed calling webhook
  "validate.gateway.networking.k8s.io"`). Status writes, which is what a gateway controller
  makes, aren't covered. 1.x validates with CEL in the CRDs instead, so the webhook adds nothing.
- **v1alpha2 HTTPRoute clients break.** After the upgrade, HTTPRoute is served at v1 and v1beta1
  only. Anything still writing `gateway.networking.k8s.io/v1alpha2` HTTPRoutes (an operator, a
  converter, a manifest in Git) gets `the server doesn't have a resource type`. Move clients to
  v1 (or v1beta1) before the upgrade. ReferenceGrant is served at v1 and v1beta1.
- **Objects survive.** Every HTTPRoute, Gateway, GatewayClass, and ReferenceGrant written before the
  upgrade reads back at v1 unchanged.
- **The safe-upgrades policy lets `-rc` versions through.** 1.6.1's policy refuses CRDs with a
  bundle version before v1.5.0, but its expression exempts any version containing `-rc`, so a
  half-upgraded v0.6.0-rc1 CRD can still be patched. A non-rc v0.x CRD (v0.6.2, say) left behind
  by a failed apply can't be: delete the `safe-upgrades.gateway.networking.k8s.io` policy, migrate,
  and apply again, which reinstalls it.
- **v0.5.x's admission server is amd64-only.** On arm64 it exits with `exec format error`, and its
  webhook blocks every Gateway API write. The v0.6.0-rc1 image is multi-arch.
- **Gloo Edge doesn't notice.** Gloo Edge 1.22.9 in classic mode on the same cluster logged nothing
  about Gateway API through any of this.

## Reset

`helpers/reset.sh` removes every Gateway API CRD, so every Gateway API object on the cluster:

```bash
CONTEXT=vcluster-docker_gwup bash bundles/gateway-api-upgrade-v06/helpers/reset.sh
kubectl --context vcluster-docker_gwup delete namespace gwup-a gwup-b
```

## Naming

Every identifier is `gwup` (Gateway API upgrade). Hosts are synthetic (`*.gwup.test`), and the
GatewayClass names a controller under `example.test` that doesn't exist.
