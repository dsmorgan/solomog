#!/usr/bin/env bash
# Shared by tests/. Needs CONTEXT. bash 3.2-safe.
: "${CONTEXT:?set CONTEXT, for example CONTEXT=vcluster-docker_geopa}"
k() { kubectl --context "$CONTEXT" "$@"; }
# from <shop|partner> <curl args>...: curl from that namespace's client pod, prints "<code> <body>"
from() { local ns="istiodemo-$1"; shift; k -n "$ns" exec deploy/client -c curl -- curl -s -m 5 -w '\n%{http_code}' "$@" | awk 'NF{l[++n]=$0} END{printf "%s ", l[n]; for(i=1;i<n;i++) printf "%s", l[i]; print ""}'; }
code() { from "$@" | awk '{print $1}'; }
check() { if [ "$2" = "$3" ]; then echo "  ✓ $1"; else echo "  ✗ $1: got '$2', want '$3'"; exit 1; fi; }
