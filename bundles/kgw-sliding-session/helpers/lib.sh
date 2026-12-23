#!/usr/bin/env bash
# Shared by tests/ and helpers/. Needs CONTEXT. bash 3.2-safe.
: "${CONTEXT:?set CONTEXT, for example CONTEXT=vcluster-docker_sess}"
k() { kubectl --context "$CONTEXT" "$@"; }
SLIDING="hash-extproc hash-transform persist-extproc persist-transform"

# client <script> [args]: run sh in the client pod with these helpers:
#   req <variant> [curl args]  → "<code> <pod> <value of the variant's Set-Cookie|-> <Max-Age|->"
#   U: the gateway's /hostname URL. The variant's cookie is named sls-<suffix>; see name().
client() {
  local script="$1"; shift
  k -n sls exec deploy/client -- sh -c '
U=http://sls.sls.svc:8080/hostname
name() { case "$1" in hash-*) echo "sls-${1#hash-}" ;; persist-permanent) echo sls-permanent ;; *) echo "sls-$1" ;; esac; }
req() {
  v="$1"; shift
  curl -s -i -m 5 -H "Host: $v.sls.test" "$@" "$U" | tr -d "\r\"" | awk -v n="$(name "$v")=" '"'"'
    /^HTTP/{code=$2}
    tolower($1)=="set-cookie:" && index($2,n)==1 {c=substr($2,length(n)+1); sub(/;.*/,"",c); m="-"; if (match($0,/Max-Age=[0-9]+/)) m=substr($0,RSTART+8,RLENGTH-8); s++}
    $1=="hostname:"{h=$2} END{print (code?code:"000"), (h?h:"-"), (c?c:"-"), (m?m:"-"), s+0}'"'"'
}
'"$script" sh "$@"
}
