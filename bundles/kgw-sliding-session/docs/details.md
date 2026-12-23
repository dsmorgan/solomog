# kgw-sliding-session: details

## Status

| | |
|---|---|
| Covers | Sliding session TTL through a transformation or ExtProc, on Maglev cookie hashing and on HTTPRoute `sessionPersistence`; behavior on scale-up, pod loss, bad cookies, and ExtProc loss |
| Needs | Enterprise kgateway; the experimental Gateway API channel (only for the `persist-*` routes); vind, for loading the ExtProc image |
| Versions | kgateway 2.3.13 (Envoy 1.38.9), Gateway API 1.6.1 |
| Verified | 7/7 on vind `sess`, 2026-12-23 |

## Which variant

| Route | Stickiness | Renewal | Scale 4 → 6 pods | Use it when |
|---|---|---|---|---|
| `persist-transform` | `sessionPersistence`, `Session` cookie | Template | 0 of 60 sessions moved | Default choice: sessions live in the pod |
| `persist-extproc` | Same | ExtProc | 0 of 60 moved | Renewal needs logic a template can't express |
| `hash-transform` | Maglev on a minted cookie | Template | 13 of 60 moved | Standard channel only, and moving sessions is acceptable |
| `hash-extproc` | Same | ExtProc | Not measured; same hashing | As above, with custom logic |
| `persist-permanent` | `sessionPersistence`, `Permanent` + `absoluteTimeout` | None | Not measured | Don't: hard cutoff, and findings 2 and 3 |
| `hash-generated` | Maglev on Envoy's generated cookie | None | Not measured | Don't, behind a load balancer: finding 5 |

The bundle's TTL is 6 s so the tests can watch it expire. For 17 minutes, set 1020 in the
templates and in `TTL_SECONDS`. Add `Secure` and `SameSite` as your app needs, in the templates and
in `COOKIE_ATTRIBUTES`.

## Tests

| Test | Asserts |
|---|---|
| `05-preflight` | Every route and policy accepted, every variant answers |
| `10-sliding-ttl` | All four sliding variants: same pod and cookie through 12 s of use, cookie dropped after 8 s idle |
| `20-absolute-timeout` | `Permanent` never renews and cuts off an active client; `idleTimeout` is rejected |
| `30-cookie-clock` | The expiry inside a `Permanent` cookie follows node uptime (passes with a note on an Envoy with the fix) |
| `40-scale-and-pod-loss` | 60 sessions per variant through a scale-up and a deleted pod: who moves, no errors, never two session cookies in one response |
| `50-cookie-uniqueness` | 20 new clients on one connection: Envoy's cookie repeats, minted ones don't |
| `60-failure-modes` | 10 malformed cookies per variant, all 200 within 2 s; ExtProc down fails open and sessions hold |

## Findings

1. **`idleTimeout` is gone from HTTPRoute.** The experimental channel has it through Gateway API
   1.5.0; 1.6.1 doesn't, and the API server answers `unknown field`. With older CRDs
   kgateway accepted it and did nothing (kgateway-dev/kgateway#12182): Envoy has no idle timeout for
   stateful sessions.
2. **A `Permanent` cookie can't slide.** Envoy sends `Set-Cookie` only when the pod changes, and
   writes the expiry inside the cookie's value. Sending the same value again with a longer
   `Max-Age` doesn't extend it. A `Session` cookie has no expiry inside, so a renewer controls it.
3. **On Envoy before 1.39, that inner expiry is on the wrong clock.** It uses the node's uptime,
   not wall time (fixed by envoyproxy/envoy#44981). With proxies on nodes that booted at different
   times, one proxy ignores another's fresh cookie and moves the session, or honors a cookie long
   after its TTL. kgateway 2.3.13 has Envoy 1.38.9; 2.4.7 builds on 1.38.7. Shown here with hand-made
   cookies on one node, not with two nodes. `Session` cookies aren't affected.
4. **Hashing moves sessions when pods come and go; `sessionPersistence` doesn't.** Losing a pod moves
   only that pod's sessions, and the response carries one new cookie. With hashing, 32 of 60 sessions
   were off their original pod after the scale-up and the pod loss, only 17 of them from the lost pod.
5. **Envoy's generated hash cookie repeats per connection.** With `ttl` on a cookie hash policy,
   Envoy generates a missing cookie from the connection's addresses: 20 new clients on one
   connection got the same cookie and the same pod. Behind a load balancer that reuses connections,
   that concentrates load. Leave `ttl` out and mint the cookie: the template uses `x-request-id`, ExtProc
   random bytes.
6. **Filter order lets either renewer defer to Envoy.** The chain is `ext_proc`, transformation,
   `stateful_session`, router, so on the response both see a cookie Envoy set, and skip theirs.
7. **Template details.** `request_header()` in a response template returns the client's original
   header, without the cookie added on the request. Repeated headers are joined with `, `. Python string
   methods such as `.split()` don't exist; filters do. A failing template logs a warning and the
   header is dropped, while the policy still shows Accepted, so test each template.
8. **`sessionPersistence` changes shape after 2.3.** Gateway API 1.7, which kgateway 2.4 uses, renames
   `sessionName` and `cookieConfig` to `cookie.name` and `cookie`. 2.4 also adds `sessionPersistence` to
   BackendConfigPolicy, which doesn't need the experimental channel. From the release notes; not
   tested here.

## Cost

`helpers/cost.sh`, 2,000 requests a second on 16 connections for 12 s, two rounds in opposite order,
one vind node, 2026-12-23. All 200s.

| Route | Proxy CPU per 1,000 requests | ExtProc CPU per 1,000 requests | p99 |
|---|---|---|---|
| No renewal | 99–109 ms | 0 | About 1 ms |
| Template | 296–317 ms | 0 | About 1 ms |
| ExtProc | 239–251 ms | 216–222 ms | About 1 ms |

The template costs about 0.2 ms of proxy CPU per request; ExtProc costs a little less in the proxy
and more in total. The ExtProc server used 11.6 MiB in its largest replica. It keeps no state between
requests, asks Envoy for headers only, and treats a cookie it can't parse as absent.

## Notes

- After the first response, a `persist-*` cookie has no `Max-Age` until the second one renews it.
- With ExtProc down, `failOpen: true` keeps traffic flowing and cookies stop being renewed, so
  sessions end one TTL after their last renewal. New clients on `hash-extproc` get no cookie and aren't
  sticky until it's back.
- If clients can set `x-request-id` themselves, `hash-transform` uses their value for new sessions.
- A `sessionPersistence` cookie holds the pod's IP and port in base64.

## Cleanup

```bash
kubectl --context vcluster-docker_<cluster> delete ns sls
```

## Naming

Public bundle: no customer names. Prefix `sls`; hosts `*.sls.test`.
