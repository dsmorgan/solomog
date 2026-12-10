#!/usr/bin/env bash
# Strict JWT on /obs-mcp-auth, from a keypair generated here rather than committed: this is a
# public repo, and a private key in git -- even a throwaway one -- is still a private key in git.
#
# The key lives in Secret obs-lab/obs-jwt-key and is reused on re-apply, so tokens minted by
# helpers/lib-obs.sh (obs_mint_jwt) stay valid. Delete the Secret to rotate.
set -euo pipefail

K="kubectl --context $CONTEXT"
NS_KEY=obs-lab
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

if ! $K get secret obs-jwt-key -n "$NS_KEY" >/dev/null 2>&1; then
  openssl genrsa -out "$work/key.pem" 2048 2>/dev/null
  $K create secret generic obs-jwt-key -n "$NS_KEY" --from-file=key.pem="$work/key.pem" >/dev/null
  echo "    generated a new JWT signing key (Secret $NS_KEY/obs-jwt-key)"
else
  $K get secret obs-jwt-key -n "$NS_KEY" -o jsonpath='{.data.key\.pem}' | base64 -d > "$work/key.pem"
  echo "    reusing the JWT signing key in Secret $NS_KEY/obs-jwt-key"
fi

b64url() { base64 | tr -d '=\n' | tr '/+' '_-'; }
n=$(openssl rsa -in "$work/key.pem" -noout -modulus 2>/dev/null | sed 's/^Modulus=//' | xxd -r -p | b64url)
jwks="{\"keys\":[{\"kty\":\"RSA\",\"kid\":\"obs-1\",\"use\":\"sig\",\"alg\":\"RS256\",\"n\":\"$n\",\"e\":\"AQAB\"}]}"

$K apply -f - <<EOF
apiVersion: enterpriseagentgateway.solo.io/v1alpha1
kind: EnterpriseAgentgatewayPolicy
metadata:
  name: obs-mcp-jwt
  namespace: agentgateway-system
spec:
  targetRefs:
    - group: gateway.networking.k8s.io
      kind: HTTPRoute
      name: obs-mcp-auth
  traffic:
    jwtAuthentication:
      mode: Strict
      providers:
        - issuer: https://obs-lab.test
          audiences: [obs]
          jwks:
            inline: '$jwks'
EOF
