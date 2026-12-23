#!/usr/bin/env bash
# Build the ExtProc image from extproc/ and load it into the vind node. No registry involved.
set -euo pipefail
: "${CONTEXT:?}"
img=sliding-session-extproc:dev; node="vcluster.cp.${CONTEXT#vcluster-docker_}"
docker inspect "$node" >/dev/null 2>&1 || {
  echo "ERROR: $CONTEXT isn't a vind cluster. Build extproc/, push it to your registry, and set the image in 20-extproc.yaml."; exit 1; }
docker build -q -t "$img" extproc >/dev/null
docker save "$img" | docker exec -i "$node" sh -c '
  ctr="$(command -v ctr || find / -name ctr -type f 2>/dev/null | head -1)"
  sock="$(find /run -name containerd.sock 2>/dev/null | head -1)"
  "$ctr" -a "$sock" -n k8s.io images import - >/dev/null'
echo "loaded $img into $node"
