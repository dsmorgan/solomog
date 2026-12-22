#!/usr/bin/env bash
# A Redis 7.0 server in the cluster, standing in for a managed one (ElastiCache, Memorystore):
# TLS only, with a password, like ElastiCache with in-transit encryption and an AUTH token.
#
# Creates, once, in namespace kgwrl:
#   kgwrl-redis-tls    a throwaway CA and a server certificate for kgwrl-redis.kgwrl.svc
#   kgwrl-redis-auth   a random password (generated here: a test credential, not a .env value)
# then the Redis Deployment and Service. Re-running keeps both Secrets.
#
# The rate limiter's copies go in kgateway-system: kgwrl-redis-auth (password) and kgwrl-redis-ca
# (the CA only, not the server key). The controller refuses a Secret in another namespace
# ("cross-namespace Secret references are not supported") and only says so in its log.
set -euo pipefail
k() { kubectl --context "$CONTEXT" "$@"; }
ns=kgwrl

if ! k -n "$ns" get secret kgwrl-redis-tls >/dev/null 2>&1; then
  d="$(mktemp -d)"; trap 'rm -rf "$d"' EXIT
  openssl req -x509 -newkey rsa:2048 -nodes -days 3650 -subj "/CN=kgwrl test CA" \
    -keyout "$d/ca.key" -out "$d/ca.crt" 2>/dev/null
  openssl req -newkey rsa:2048 -nodes -subj "/CN=kgwrl-redis.kgwrl.svc" \
    -keyout "$d/tls.key" -out "$d/tls.csr" 2>/dev/null
  printf 'subjectAltName=DNS:kgwrl-redis.kgwrl.svc,DNS:kgwrl-redis.kgwrl.svc.cluster.local,DNS:kgwrl-redis\n' > "$d/ext"
  openssl x509 -req -in "$d/tls.csr" -CA "$d/ca.crt" -CAkey "$d/ca.key" -CAcreateserial \
    -days 3650 -extfile "$d/ext" -out "$d/tls.crt" 2>/dev/null
  k -n "$ns" create secret generic kgwrl-redis-tls \
    --from-file=ca.crt="$d/ca.crt" --from-file=tls.crt="$d/tls.crt" --from-file=tls.key="$d/tls.key"
fi
if ! k -n "$ns" get secret kgwrl-redis-auth >/dev/null 2>&1; then
  k -n "$ns" create secret generic kgwrl-redis-auth \
    --from-literal=password="$(openssl rand -hex 16)" --from-literal=username=default
fi

# The rate limiter's copies, in the extension namespace.
k -n "$ns" get secret kgwrl-redis-auth -o json \
  | jq '{apiVersion, kind, type, data, metadata: {name: .metadata.name, namespace: "kgateway-system", labels: {"solomog.io/bundle": "kgw-ratelimit-redis"}}}' \
  | k apply -f -
k -n "$ns" get secret kgwrl-redis-tls -o json \
  | jq '{apiVersion, kind, type, data: {"ca.crt": .data["ca.crt"]}, metadata: {name: "kgwrl-redis-ca", namespace: "kgateway-system", labels: {"solomog.io/bundle": "kgw-ratelimit-redis"}}}' \
  | k apply -f -

k apply -f - <<'YAML'
apiVersion: apps/v1
kind: Deployment
metadata: {name: kgwrl-redis, namespace: kgwrl, labels: {app: kgwrl-redis, solomog.io/bundle: kgw-ratelimit-redis}}
spec:
  replicas: 1
  selector: {matchLabels: {app: kgwrl-redis}}
  template:
    metadata:
      labels: {app: kgwrl-redis}
      annotations: {sidecar.istio.io/inject: "false"}
    spec:
      containers:
        - name: redis
          image: redis:7.0.15-alpine
          args: ["redis-server", "--port", "0", "--tls-port", "6379",
                 "--tls-cert-file", "/tls/tls.crt", "--tls-key-file", "/tls/tls.key",
                 "--tls-ca-cert-file", "/tls/ca.crt", "--tls-auth-clients", "no",
                 "--requirepass", "$(REDIS_PASSWORD)", "--save", "", "--appendonly", "no"]
          env:
            - name: REDIS_PASSWORD
              valueFrom: {secretKeyRef: {name: kgwrl-redis-auth, key: password}}
          ports: [{containerPort: 6379}]
          volumeMounts: [{name: tls, mountPath: /tls, readOnly: true}]
          resources: {requests: {cpu: 50m, memory: 64Mi}}
      volumes:
        - name: tls
          secret: {secretName: kgwrl-redis-tls}
---
apiVersion: v1
kind: Service
metadata: {name: kgwrl-redis, namespace: kgwrl, labels: {solomog.io/bundle: kgw-ratelimit-redis}}
spec:
  selector: {app: kgwrl-redis}
  ports: [{name: tls-redis, port: 6379, targetPort: 6379}]
YAML
k -n "$ns" rollout status deploy/kgwrl-redis --timeout=120s
