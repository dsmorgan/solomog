#!/usr/bin/env bash
# Install Gloo Edge Enterprise through the gloo-edge product (`solomog gloo-edge`), with extauth
# running as a sidecar inside the gateway-proxy pod and talking to Envoy over a Unix socket.
# This hook only renders the bundle's tuning (replicas, resources, access log, Envoy args) into
# a values file and hands it to the product module; the module owns the chart, version and
# license.
#
# Extauth sidecar: GLOO_EDGE_EXTAUTH=sidecar. The chart's default is a standalone extauth
# Deployment (standaloneDeployment: true), which wins over envoySidecar, so the module sets both.
# The Settings then point at the `extauth-sidecar` Upstream (a Unix socket pipe).
#
# Version: GLOO_EDGE_VERSION from versions.env. For one run, prefix the shell:
#   GLOO_EDGE_VERSION=1.21.17 solomog apply BUNDLE=gloo-edge-extauth-opa CLUSTER=<c>
#
# Knobs (environment on the apply line, all optional; pass the same ones on every apply or
# Helm reverts them):
#   EDGEOPA_REPLICAS             gateway-proxy replicas                  default 1
#   EDGEOPA_PROXY_CPU_REQUEST    gateway-proxy container CPU request     default 50m
#   EDGEOPA_PROXY_CPU_LIMIT      gateway-proxy container CPU limit       default 1
#   EDGEOPA_EXTAUTH_CPU_REQUEST  extauth container CPU request           default unset (no resources)
#   EDGEOPA_EXTAUTH_CPU_LIMIT    extauth container CPU limit             default unset (no resources)
#   EDGEOPA_EXTAUTH_LOG_LEVEL    extauth LOG_LEVEL (debug|info|warn|...) default unset (info)
#   EDGEOPA_EXTAUTH_TIMEOUT      Settings extauth requestTimeout         default unset (200ms)
#   EDGEOPA_ENVOY_CONCURRENCY    Envoy --concurrency (worker threads)    default unset (node cores)
#   EDGEOPA_RATE_LIMIT           true → Gloo Edge rate limiter + Redis   default false
# License: GLOO_GATEWAY_LICENSE_KEY from .env (falls back to SOLO_LICENSE_KEY).
set -euo pipefail

: "${CONTEXT:?run through solomog apply}"
REPLICAS="${EDGEOPA_REPLICAS:-1}"
PX_REQ="${EDGEOPA_PROXY_CPU_REQUEST:-50m}"
PX_LIM="${EDGEOPA_PROXY_CPU_LIMIT:-1}"
EA_REQ="${EDGEOPA_EXTAUTH_CPU_REQUEST:-}"
EA_LIM="${EDGEOPA_EXTAUTH_CPU_LIMIT:-}"
EA_LOG="${EDGEOPA_EXTAUTH_LOG_LEVEL:-}"
EA_TIMEOUT="${EDGEOPA_EXTAUTH_TIMEOUT:-}"
ENVOY_CONC="${EDGEOPA_ENVOY_CONCURRENCY:-}"
RATE_LIMIT="${EDGEOPA_RATE_LIMIT:-false}"
case "$RATE_LIMIT" in true|false) ;; *) echo "ERROR: EDGEOPA_RATE_LIMIT=$RATE_LIMIT: use true or false" >&2; exit 1 ;; esac
# shellcheck source=/dev/null
. "${SOLOMOG_LIB:?run through solomog apply}/gloo-edge.sh"

values="$(mktemp)"
trap 'rm -f "$values"' EXIT

# Extauth container resources: none unless asked for, which is what a default install renders.
ea_resources=""
if [ -n "$EA_REQ" ] || [ -n "$EA_LIM" ]; then
  ea_resources="        resources:"
  [ -n "$EA_REQ" ] && ea_resources="$ea_resources
          requests:
            cpu: \"$EA_REQ\""
  [ -n "$EA_LIM" ] && ea_resources="$ea_resources
          limits:
            cpu: \"$EA_LIM\""
fi
ea_log=""
[ -n "$EA_LOG" ] && ea_log="        logLevel: \"$EA_LOG\""
# Only render `deployment:` when it has keys. An empty `deployment:` is YAML null, and Helm
# treats a null value as "delete this key", which would wipe the chart's extauth image defaults.
ea_deployment=""
if [ -n "$ea_log$ea_resources" ]; then
  ea_deployment="      deployment:"
  [ -n "$ea_log" ] && ea_deployment="$ea_deployment
$ea_log"
  [ -n "$ea_resources" ] && ea_deployment="$ea_deployment
$ea_resources"
fi
# Envoy starts one worker per node core unless told otherwise; the CPU limit doesn't change that.
# The chart quotes each extraEnvoyArgs item as one argv entry, so flag and value are two items.
envoy_args=""
[ -n "$ENVOY_CONC" ] && envoy_args="      extraEnvoyArgs:
        - --concurrency
        - \"$ENVOY_CONC\""
ea_timeout=""
[ -n "$EA_TIMEOUT" ] && ea_timeout="      requestTimeout: \"$EA_TIMEOUT\""
# Same null rule for `extAuth:`: render it only when a knob gives it keys.
ea_block=""
[ -n "$ea_timeout$ea_deployment" ] && ea_block="    extAuth:
$ea_timeout
$ea_deployment"

# The product module adds the license and the extauth sidecar flags (GLOO_EDGE_EXTAUTH=sidecar).
# Keep Redis even with rate limiting off: the extauth container reads its password from the
# `redis` Secret, and redis.disabled removes that Secret (CreateContainerConfigError).
cat >"$values" <<EOF
global:
  extensions:
    rateLimit:
      enabled: $RATE_LIMIT
$ea_block
gloo:
  discovery:
    enabled: false
  gatewayProxies:
    gatewayProxy:
      kind:
        deployment:
          replicas: $REPLICAS
      service:
        type: ClusterIP
$envoy_args
      podTemplate:
        resources:
          requests:
            cpu: "$PX_REQ"
            memory: 256Mi
          limits:
            cpu: "$PX_LIM"
            memory: 1Gi
      gatewaySettings:
        # Log every request, including 403s. response_code_details tells ext_authz_denied
        # (a policy said no) from ext_authz_error (extauth failed or timed out).
        accessLoggingService:
          accessLog:
            - fileSink:
                path: /dev/stdout
                jsonFormat:
                  test_id: "%REQ(X-EDGEOPA-TEST)%"
                  method: "%REQ(:METHOD)%"
                  path: "%REQ(X-ENVOY-ORIGINAL-PATH?:PATH)%"
                  response_code: "%RESPONSE_CODE%"
                  response_code_details: "%RESPONSE_CODE_DETAILS%"
                  response_flags: "%RESPONSE_FLAGS%"
                  duration: "%DURATION%"
                  x_forwarded_for: "%REQ(X-FORWARDED-FOR)%"
                  upstream_cluster: "%UPSTREAM_CLUSTER%"
EOF

echo "    replicas=$REPLICAS proxy cpu=$PX_REQ/$PX_LIM extauth cpu=${EA_REQ:-none}/${EA_LIM:-none}" \
     "extauth log=${EA_LOG:-info} timeout=${EA_TIMEOUT:-200ms} envoy concurrency=${ENVOY_CONC:-cores}" \
     "rate limit=$RATE_LIMIT"
GLOO_EDGE_EXTAUTH=sidecar gloo_edge_sync "$CONTEXT" "$values"

kubectl --context "$CONTEXT" -n gloo-system rollout status deploy/gateway-proxy --timeout=300s
