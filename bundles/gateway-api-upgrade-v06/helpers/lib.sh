#!/usr/bin/env bash
# Shared by tests. Needs CONTEXT (solomog sets it for tests).
: "${CONTEXT:?set CONTEXT (solomog sets it for tests)}"
k() { kubectl --context "$CONTEXT" "$@"; }
GROUP=gateway.networking.k8s.io
WANT="${GWUP_TO:-${KGATEWAY_GATEWAY_API_VERSION:-1.6.1}}"; WANT="v${WANT#v}"
gw_crds() { k get crd -o name | sed 's|.*/||' | grep "\.$GROUP\$"; }
