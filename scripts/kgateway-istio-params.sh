#!/usr/bin/env bash
# Write GatewayParameters/istio-mesh in kgateway-system: the Istio sidecar settings that
# kgateway's auto mTLS (KGW_ENABLE_ISTIO_AUTO_MTLS) puts in every gateway proxy pod of the
# default GatewayClass, read from the istiod already on the cluster. Called from the kgateway
# helmfile's presync hook when KGATEWAY_ISTIO_MTLS=true; the chart's gatewayClassParametersRefs
# then points the class at this object.
#
#   kgateway-istio-params.sh <kube-context>
#
# Without it the injected istio-proxy uses kgateway's built-in defaults: proxyv2 1.30.1, cluster
# "Kubernetes", mesh "cluster.local". istiod rejects that identity whenever the mesh names its
# cluster (solomog names it after the vind cluster), so the sds container never gets a
# certificate and the proxy never becomes ready. The image follows istiod so the sidecar stays
# on the control plane's version.
#
# A Gateway in another GatewayClass, or one whose own parameters set spec.kube.istio, doesn't
# use this object: give those the same settings on their EnterpriseKgatewayParameters.
# Messages go to stdout because helmfile's showlogs prints only a hook's stdout.
set -euo pipefail
ctx="${1:?kube context}"
ns="${ISTIO_NAMESPACE:-istio-system}"
k() { kubectl --context "$ctx" "$@"; }

dep="$(k -n "$ns" get deploy -l app=istiod -o json 2>/dev/null | jq -c '.items[0] // empty')"
if [ -z "$dep" ]; then
  echo "ERROR: KGATEWAY_ISTIO_MTLS=true but there's no istiod in $ns on $ctx. Install Istio first:"
  echo "       solomog kgateway:with-istio CLUSTER=<cluster>   (installs both, in order)"
  exit 1
fi
rev="$(echo "$dep" | jq -r '.metadata.labels["istio.io/rev"] // "default"')"
image="$(echo "$dep" | jq -r '.spec.template.spec.containers[] | select(.name=="discovery") | .image')"
cluster_id="$(echo "$dep" | jq -r '[.spec.template.spec.containers[] | select(.name=="discovery") | .env[]? | select(.name=="CLUSTER_ID") | .value][0] // "Kubernetes"')"
cm=istio; [ "$rev" = default ] || cm="istio-$rev"
mesh_id="$(k -n "$ns" get cm "$cm" -o jsonpath='{.data.mesh}' 2>/dev/null | awk '$1=="meshId:" {print $2; exit}')"
mesh_id="${mesh_id:-cluster.local}"
svc="$(k -n "$ns" get svc -l "app=istiod,istio.io/rev=$rev" -o jsonpath='{.items[0].metadata.name}' 2>/dev/null || true)"
svc="${svc:-istiod}"

# <registry>/pilot:<tag> → registry, tag. The sidecar image is <registry>/proxyv2:<tag>.
registry="${image%/*}"; tag="${image##*:}"
case "$image" in */pilot:*) ;; *)
  echo "ERROR: can't derive the sidecar image from istiod's image '$image' (want <registry>/pilot:<tag>)."
  exit 1 ;;
esac

echo "Istio sidecar for kgateway proxies: $registry/proxyv2:$tag, cluster $cluster_id, mesh $mesh_id, discovery $svc.$ns.svc:15012"
k apply --server-side --field-manager=solomog -f - <<YAML
apiVersion: gateway.kgateway.dev/v1alpha1
kind: GatewayParameters
metadata:
  name: istio-mesh
  namespace: kgateway-system
  labels: {app.kubernetes.io/managed-by: solomog}
spec:
  kube:
    istio:
      istioProxyContainer:
        image: {registry: "$registry", repository: proxyv2, tag: "$tag"}
        istioDiscoveryAddress: "$svc.$ns.svc:15012"
        istioMetaClusterId: "$cluster_id"
        istioMetaMeshId: "$mesh_id"
YAML
