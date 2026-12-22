#!/usr/bin/env bash
# Upgrade a cluster's Gateway API standard CRDs from v0.x (or any older bundle) to <version>,
# keeping every existing object. Safe to rerun; a no-op when there's nothing to do.
#
#   CONTEXT=<kube-context> bash helpers/upgrade-gateway-api.sh 1.6.1
#
# Steps, each only when needed:
#   1. Server dry run of the target install. A plain apply over v0.6 fails part-way (ReferenceGrant
#      is stored at v1alpha2, which 1.x doesn't list) and leaves a mix of old and new CRDs.
#   2. Remove the v0.x validating webhook and admission server. It survives the upgrade, still
#      intercepts v1 writes (failurePolicy Fail), and blocks them whenever its server is down.
#   3. Storage migration, for each CRD whose status.storedVersions names a version the target
#      doesn't list: make a version both list the storage version, rewrite every object so it's
#      stored there, and drop the old version from storedVersions.
#   4. Server-side apply of the target, taking ownership of fields step 3 patched.
#   5. Trim: rewrite objects again so each CRD's storedVersions holds only its storage version
#      (v1), so the next Gateway API release can drop v1beta1 without this procedure.
# The Kubernetes procedure behind 3 and 5: "Upgrade existing objects to a new stored version" in
# https://kubernetes.io/docs/tasks/extend-kubernetes/custom-resources/custom-resource-definition-versioning/
set -euo pipefail
: "${CONTEXT:?set CONTEXT to the kube context}"
want="${1:?target Gateway API version, for example 1.6.1}"; want="${want#v}"
k() { kubectl --context "$CONTEXT" "$@"; }
group=gateway.networking.k8s.io

tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT
target="$tmp/standard-install.yaml"
curl -sfL -o "$target" "https://github.com/kubernetes-sigs/gateway-api/releases/download/v$want/standard-install.yaml"

bundle_of() { k get crd "$1" -o jsonpath='{.metadata.annotations.gateway\.networking\.k8s\.io/bundle-version}' 2>/dev/null || true; }
# target_versions <crd> — the versions the target lists for that CRD, one per line.
# yq prints a --- between documents; drop it.
yqs() { yq -r "$1" "$target" | grep -vx -- '---'; }
target_versions() { yqs "select(.kind==\"CustomResourceDefinition\" and .metadata.name==\"$1\") | .spec.versions[].name"; }
target_storage() { yqs "select(.kind==\"CustomResourceDefinition\" and .metadata.name==\"$1\") | .spec.versions[] | select(.storage) | .name"; }
# rewrite <crd> — an update of every object, which stores each at the CRD's current storage version.
rewrite() {
  local plural="${1%%.*}" n
  n="$(k get "$plural.$group" -A -o name 2>/dev/null | wc -l | tr -d ' ')"
  [ "$n" -gt 0 ] || return 0
  k get "$plural.$group" -A -o json | k replace -f - >/dev/null
  echo "    rewrote $n $plural"
}

crds="$(yqs 'select(.kind=="CustomResourceDefinition") | .metadata.name')"
echo "Gateway API on $CONTEXT: $(bundle_of gateways.$group || true) → v$want"

# 1. Dry run.
if k apply --server-side --force-conflicts --dry-run=server -f "$target" >"$tmp/dry" 2>&1; then
  echo "  1. dry run: clean"
else
  echo "  1. dry run: a plain apply would fail part-way:"
  # kubectl also warns about migrating client-side-apply annotations; that part is harmless.
  grep -vE 'serverside-applied|^Warning: failed to migrate' "$tmp/dry" | sed 's/^/       /' | cut -c1-300
fi

# 2. The v0.x webhook.
if k get validatingwebhookconfiguration gateway-api-admission >/dev/null 2>&1 ||
   k -n gateway-system get deploy gateway-api-admission-server >/dev/null 2>&1; then
  echo "  2. removing the v0.x webhook gateway-api-admission and namespace gateway-system"
  k delete validatingwebhookconfiguration gateway-api-admission --ignore-not-found
  k delete clusterrolebinding,clusterrole gateway-api-admission --ignore-not-found
  k delete namespace gateway-system --ignore-not-found --timeout=90s
else
  echo "  2. no v0.x webhook"
fi

# 3. Storage migration for versions the target drops.
migrated=0
for crd in $crds; do
  k get crd "$crd" >/dev/null 2>&1 || continue
  stored="$(k get crd "$crd" -o jsonpath='{.status.storedVersions[*]}')"
  tv="$(target_versions "$crd")"
  stale=""
  for v in $stored; do echo "$tv" | grep -qx "$v" || stale="$stale $v"; done
  [ -n "$stale" ] || continue
  migrated=1
  # The new storage version: the target's, if the installed CRD has it; else any installed
  # version the target also lists.
  have_versions="$(k get crd "$crd" -o jsonpath='{range .spec.versions[*]}{.name}{"\n"}{end}')"
  ts="$(target_storage "$crd")"
  if echo "$have_versions" | grep -qx "$ts"; then new="$ts"; else
    new="$(echo "$have_versions" | while read -r v; do echo "$tv" | grep -qx "$v" && echo "$v"; done | head -1)"
  fi
  [ -n "$new" ] || { echo "  ✗ $crd: no version in common between installed and target; can't migrate"; exit 1; }
  echo "  3. $crd: stored [$stored], target drops [${stale# }]; storage → $new"
  patch="$(k get crd "$crd" -o json | jq -c --arg n "$new" '[.spec.versions | to_entries[] | {op: "replace", path: "/spec/versions/\(.key)/storage", value: (.value.name == $n)}]')"
  k patch crd "$crd" --type=json -p "$patch" >/dev/null
  rewrite "$crd"
  k patch crd "$crd" --subresource=status --type=merge -p "{\"status\":{\"storedVersions\":[\"$new\"]}}" >/dev/null
done
[ "$migrated" = 1 ] || echo "  3. no stored versions to migrate"

# 4. Apply.
k apply --server-side --force-conflicts -f "$target" | grep -v 'serverside-applied' || true
echo "  4. applied v$want"

# 5. Trim storedVersions to the storage version.
for crd in $crds; do
  stored="$(k get crd "$crd" -o jsonpath='{.status.storedVersions[*]}')"
  ts="$(target_storage "$crd")"
  [ "$stored" = "$ts" ] && continue
  echo "  5. $crd: stored [$stored] → [$ts]"
  rewrite "$crd"
  k patch crd "$crd" --subresource=status --type=merge -p "{\"status\":{\"storedVersions\":[\"$ts\"]}}" >/dev/null
done

echo "Result:"
k get crd -o custom-columns=CRD:.metadata.name,STORED:.status.storedVersions,BUNDLE:.metadata.annotations.gateway\\.networking\\.k8s\\.io/bundle-version | grep -E "^CRD|$group" | sed 's/^/  /'
