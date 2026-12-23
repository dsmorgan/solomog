# Product files for `solomog graph`

Each product is two files here, and nothing in `graph.sh`, `page.js`, or another product changes when you add one:

- `<id>.json`: the registry. Which resources to read, how to recognize the product, how to draw its kinds.
- `<id>.jq`: the model. Objects in, nodes and edges out.

`agentgateway` and `kagent` are marked `builtin`: their models predate this layout and live one directory up.
`../../../testdata/graph/stub/` is a complete small example.

## Registry

| Field | Meaning |
|---|---|
| `id`, `label`, `order` | View name and left-to-right position. |
| `controller` | Regex on the GatewayClass `controllerName`. It decides which Gateways, and so which routes, are yours. Omit it if the product has no Gateway API Gateways. |
| `detect` | Resource names. One object of any of them means the product is present. Leave out kinds that other products share, or that an install creates by itself. |
| `resources` | `{name, kind, scope}`. `name` is the full resource name (`plural.group`). Set `scope: "cluster"` for cluster-scoped kinds. `core.json` already covers Gateway API kinds, Deployments, Pods, and Services. List a shared kind in every product that reads it. |
| `kinds` | Style per kind, in legend order: `color`, `shape` (a Cytoscape shape), `w`, `h`, optional `label`. Kinds in `core.json` and `agentgateway.json` are already styled; don't redefine them. |
| `unusedNote` | Panel text for unused config. |

If another API group has a kind with the same name, key the style `<id>/<Kind>`, set a `label` such as
`VirtualService (Gloo Edge)`, and put `kindKey: "<id>/<Kind>"` on the node.

## Model

Runs with `-L lib/graph`, so start with `include "common";`. Inputs:

- `$snap[0]`: every object the registries list, each with `_rtype` (its full resource name).
- `$own[0]`: `{gateways: {"ns/name": id}, classes: {name: id}, routes: {"<rtype> ns/name": [id, …]}}` from `ownership.jq`, plus
  `delegations: [{parent, child, via}]`, resolved for you. `own_id` turns those keys into ids. Draw only what is yours.
- `$honorStatus`, `$fileMode`: `"true"` or `"false"`. The helpers in `common.jq` handle the first.

Output: `{edition, version, elements, objs, skipped}`.

- `objs` maps node id to object, for the YAML panel.
- `skipped` lists the kinds of objects that are yours but that you don't draw, one entry per object. Every object is either drawn or listed.

### Nodes

Use `node({...})` on the object. Set `role`, `status`, and `detail` (shown as panel rows; values are strings or arrays of strings).
`status` is `ok`, `warn`, `bad`, or `na`.

| Flag | Effect |
|---|---|
| `root: true` | Top of the tree, and where the unused check starts. Usually the Gateways. |
| `config: true` | Marked unused when no root reaches it. |
| `aux: true` | Hidden until "control-plane services" is checked. |
| `role: "policy"` | Attached config. |

Ids come from `oid` (an object) or `rid($rtype; $ns; $name)` (a ref). Never build one by hand: that's what makes a Service
that two products use a single node.

### Edges

The source holds the reference. `edge(source; target; rel; kind)` for traffic, `up_edge(...)` when the source attaches to
its target (`parentRef`, `targetRef`). Pipe repeated refs through `count_edges`.

You don't need to check that a target exists. `merge.jq` adds the node for a Service that exists, draws a dashed ghost for an object
that isn't in the snapshot, and drops an edge to an object that exists but nothing draws.
The `kind` you pass is the ghost's kind; for a colliding kind, pass its style key (`istio/Gateway`).

Skip a `parentRef` to a Gateway that another product owns (`$own[0].gateways` names someone else). That product's model draws it,
and `merge.jq` joins the two halves of the route. Do draw a `parentRef` to a Gateway that isn't in the snapshot.

Reuse these relation names, because the page styles them: `gatewayClassName`, `controllerName`, `manages`, `pod`, `config`.
The control-plane chain matches agentgateway: Gateway → GatewayClass → controller Deployment → (`manages`) Gateway.

Direction matters. The page follows it to highlight a node's path, to decide what a filter keeps, and to find unused config.
It doesn't follow `gatewayClassName`, `controllerName`, `manages`, `extension`, or `permits`, because one controller would connect
every Gateway to every other.

### ReferenceGrants

Build a `crossing` for each ref that leaves its namespace and pass them all to `grants_for` in `common.jq`. `grant_fields` and
`grant_edges` draw the result, and name the routes that use each grant.

### Style

- Top-down trees. No compound boxes.
- One node per object, never one per rule. Put rule-level detail in the edge label or panel.
- Put secret references in the panel by name. Never draw a Secret or read one.

## Tests

- `scripts/test-graph-<id>.sh`, using `lib/graph/test/render.sh`. `scripts/test-graph.sh` finds and runs all of them.
- Fixtures go in `scripts/testdata/graph/<id>/`. `scripts/graph-capture.sh` makes one from a cluster. Only public bundles; read it before you commit it.
- `CHROME` checks use `page_state`. Set `PICK=<node id>` to select a node, or `FILTER_TEXT=` to type in the filter. Look at the picture too: `lib/graph/test/shot.sh <html> <png> [view]`.
