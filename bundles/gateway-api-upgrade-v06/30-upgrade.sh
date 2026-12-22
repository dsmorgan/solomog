#!/usr/bin/env bash
# Upgrades Gateway API to the target (GWUP_TO, default KGATEWAY_GATEWAY_API_VERSION from
# versions.env) with helpers/upgrade-gateway-api.sh. A no-op once the cluster is there.
set -euo pipefail
exec bash helpers/upgrade-gateway-api.sh "${GWUP_TO:-${KGATEWAY_GATEWAY_API_VERSION:-1.6.1}}"
