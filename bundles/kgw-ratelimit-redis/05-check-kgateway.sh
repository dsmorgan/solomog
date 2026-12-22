#!/usr/bin/env bash
# Needs enterprise kgateway (solomog kgateway); installs nothing.
set -euo pipefail
if ! kubectl --context "$CONTEXT" get gatewayclass enterprise-kgateway >/dev/null 2>&1; then
  echo "Error: enterprise kgateway isn't on ${CLUSTER}. Install it first:" >&2
  echo "  solomog kgateway CLUSTER=${CLUSTER} KGATEWAY_HA=true" >&2
  exit 1
fi
