# Spec: `solomog graph` for kgateway, Gloo Edge, and Istio

Status: agreed 2026-12-23. Phases 1, 2, and 3 are done. Phase 4 is optional and not decided. The contract for product files is
[`scripts/lib/graph/products/README.md`](../../scripts/lib/graph/products/README.md).

## Goal

`solomog graph CLUSTER=<c>` draws the kgateway, Gloo Edge, and Istio config on a cluster, alone or
together, with the same node panel, status colors, and unused-config view that agentgateway and kagent
have. On a cluster with Gloo Edge and kgateway side by side, one picture shows both paths to the same
backend.

## Today

- With no agentgateway, kagent, or Substrate on the cluster, graph prints "nothing to graph" and exits.
- With agentgateway installed next to kgateway, every HTTPRoute is drawn on the agentgateway side. Routes that belong
  to kgateway show up as unused agentgateway config.
- A Gateway is matched by class name (`agentgateway` in the name) and by Gateway name without its namespace.
- `scripts/graph.sh` is about 1,400 lines: collection, the agentgateway model, HTML, CSS, and JavaScript. kagent has
  its own model file, `lib/graph/kagent.jq`, and that split works well. Colors, shapes, legend order, views, and layout
  roots are hard-coded in the page.
- `INPUT=` mode and `scripts/test-graph-files.sh` render from files with no cluster. That's how
  each product can be built and tested independently.

## Design

1. **One model file per product,** like `kagent.jq`: objects in, `{elements, objs}` out. New: `kgateway.jq`, `gloo-edge.jq`,
   `istio.jq`.
2. **One registry file per product** for the resources to fetch and for each kind's color, shape, legend order, view, and
   layout role. The page and collector read it, so a product adds files and doesn't edit shared code.
3. **Ownership by controller, not by name.** A Gateway belongs to the product in its GatewayClass's `controllerName`.
   A route belongs to its parent's product, followed through delegation. A route with parents in two products is drawn
   once and linked to both.
4. **One node per Kubernetes object.** IDs are the full resource name plus `<namespace>/<name>` in every model.
   Kinds that agentgateway graphs already draw keep their short IDs, such as `httproute:`, so those graphs and their links don't change. The two products' `AuthConfig`
   and `Gateway` kinds stay apart, and a Service or RateLimitConfig used by both is one shared node.
5. **Same look.** Top-down trees, one per product, placed left to right, no compound boxes. Shared Services sit under the
   trees that use them.

### What each product draws

| Product | Path | Attached config | Status from |
|---|---|---|---|
| kgateway | GatewayClass → controller → Gateway → HTTPRoute → child HTTPRoutes (by label or name) → Service or Backend | EnterpriseKgatewayTrafficPolicy, TrafficPolicy, ListenerPolicy, BackendConfigPolicy, GatewayExtension, DirectResponse, parameters, AuthConfig, RateLimitConfig, WAFPolicy, ReferenceGrant; extauth, rate limiter, and cache Deployments per class | `status.parents`, `status.ancestors` |
| Gloo Edge | gloo → Gateway → VirtualService → RouteTables (by selector or name, nested) → Upstream or UpstreamGroup → Service | AuthConfig, RateLimitConfig, Settings, option CRs, extauth sidecar or Deployment | `status.statuses[<ns>].state` |
| Istio | istiod → Gateway → VirtualService → DestinationRule → Service; ServiceEntry; waypoints | PeerAuthentication, AuthorizationPolicy, RequestAuthentication, Sidecar, EnvoyFilter, Telemetry | Mostly none; drawn neutral |

An Istio policy that covers a namespace or the mesh is drawn as one node with its scope in the label, not as an edge to every
workload.

## Phases

### Phase 1: foundation (one agent, sequential)

Everything after this depends on it, so it isn't split.

- Move the page's JavaScript and the agentgateway model out of `graph.sh` into files under `lib/graph/`. No visible change.
- Add the registry, controller-based ownership, and shared node IDs.
- Capture fixtures from the live clusters into `scripts/testdata/graph/`: public bundles only, no Secrets, server-managed fields removed.
- Write the contract that a product's files must meet, and a test runner that finds `test-graph-<product>.sh`.

**Done when** the current file tests pass, agentgateway and kagent output is the same as before for the fixtures and
one live check, and an empty stub product renders.

### Phase 2: three products in parallel (three agents)

Each agent works in its own git worktree and owns only its model, registry, fixtures, and test file.

| Agent | Test bed | Must show |
|---|---|---|
| A: kgateway | `sess`, `kgw`, `geopa` | Delegation by label, policy on one rule (`sectionName`), policy → GatewayExtension → ExtProc Service, class → extensions |
| B: Gloo Edge | `geopa` | Shared RouteTable under several VirtualServices, extauth sidecar, a missing child |
| C: Istio | `geopa`, `kgw`, plus a small new bundle | STRICT PeerAuthentication on a namespace, DestinationRule subsets, a ServiceEntry |

Agents only read from the clusters. Istio needs the new bundle because the clusters hold one PeerAuthentication each and no
routing objects.

**Done when** each product renders alone from fixtures and from its live cluster, with every object either drawn or listed as
skipped.

### Phase 3: bring them together (one agent, then one reviewer)

- Merge the three and check mixed clusters: `geopa` has Gloo Edge, kgateway, and Istio.
- Views for each product and `all`, shared Services, and cross-product edges.
- **Filters.** `geopa` holds several bundles, so one picture is crowded. Filter by namespace and by `solomog.io/bundle` label in
  the page, and preselect with `FILTER=`. Click a node to highlight its full path.
- Collapse large groups (for example, 515 tenants on one child) into one node with a count.
- A fresh agent reviews the merged result against live `kubectl` output, looking for missing or wrong edges.
- Help text, AGENTS.md, and README.

**Done when** each of the four clusters renders correctly, and screenshots are checked by eye.

**Found in phase 2, and done here:**

- Edges between nodes in the same row run straight through whatever sits between them. Curve them.
- Edge labels overlap when a route has many children and policies.
- A Gloo Edge `Warning` reads "inactive"; the "unused" border hides a red status.
- The "referenced by" row leaves out the rule name that the edge shows.
- In the `all` view, ReferenceGrants on a shared Service float above their tree.
- A very large input renders slowly. The per-node `kubectl-neat` loop is the likely cause.
- Read UDPRoutes and DaemonSets. Show Gateway API ReferenceGrants for Istio.
- A ReferenceGrant's "used by" row gives only the kind and namespace. Name the routes that depend on the grant.
- Selecting a ReferenceGrant highlights those routes and their edges to the target. Don't draw permanent edges from the grant to the
  routes: `from` names a namespace, not a route.

**Added after the phase 3 spot check, and done here:**

- Views combine, so Gloo Edge and kgateway can be compared without Istio. `VIEW=` presets them.
- A Service's panel lists the policies that cover it, also when their product is hidden.

**Known limits, from the phase 3 review:**

- An HTTPRoute on an Istio Gateway points straight at its Service, even when a DestinationRule applies to that host. A
  VirtualService goes through the rule. Confirm how Istio picks the rule for a Gateway API gateway before drawing it.
- Selecting a policy that covers one rule highlights the paths of all the route's rules. The label on the edge names the rule.
- An AgentgatewayPolicy and an EnterpriseAgentgatewayPolicy with the same namespace and name share one node ID, so one is drawn.
- agentgateway's TCPRoutes, TLSRoutes, UDPRoutes, and ReferenceGrants are reported, not drawn.

### Phase 4: warnings on the graph (two agents in parallel, optional)

Mark known traps on the node, with the reason in its panel:

- **kgateway and Gloo Edge:** child route near or over 32 parents; stale `observedGeneration`; delegation label that selects nothing; policy that
  covers more rules than intended; extauth with a low or missing CPU request; `Permanent` session cookie on Envoy before 1.39.
- **Istio:** STRICT namespace reached by a gateway without mesh identity; gateway sidecar image more than one minor from istiod.

## Why three agents and not more

Phase 2 is the only stage with truly separate work. Splitting phase 1 would put several agents in the same 1,400-line file, and
splitting a product would divide one set of node IDs between two writers. Parallel work shortens phase 2 to its slowest product
and costs more tokens than doing it in sequence, because each agent has to load the contract and examples.

## Out of scope

- Gloo Gateway (gloo-ee in Gateway API mode). No cluster runs it. The Gloo Edge model leaves room for it.
- Live Envoy config per proxy. `solomog envoy` covers that; graph shows Kubernetes config.
- Multicluster mesh, and the traffic between workloads that Kiali shows.

## Risks

- **Regressions in agentgateway and kagent.** Phase 1 compares output before and after.
- **Crowded pictures.** If filters aren't enough for `geopa`, move them ahead of phase 2's merge.
- **`Taskfile.yaml` and `AGENTS.md`** have uncommitted staged changes. Phase 3 edits both.
