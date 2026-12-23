# common.jq — helpers for the product models in products/<id>.jq. See products/README.md.
#
# Callers run with --arg honorStatus true|false. File renders ignore .status unless it is honored.

def honor: $honorStatus == "true";

# ── Node ids. One Kubernetes object has one id in every model, so a Service or RateLimitConfig
# that two products use is one node. The short prefixes are the ids agentgateway graphs already
# use (and people deep-link to); every other resource uses its full name.
def id_prefix:
  { "gateways.gateway.networking.k8s.io":"gateway", "gatewayclasses.gateway.networking.k8s.io":"gatewayclass",
    "httproutes.gateway.networking.k8s.io":"httproute", "grpcroutes.gateway.networking.k8s.io":"grpcroute",
    "listenersets.gateway.networking.k8s.io":"listenerset", "enterpriselistenersets.enterprise.solo.io":"enterpriselistenerset",
    "serviceentries.networking.istio.io":"serviceentry", "authconfigs.extauth.solo.io":"authconfig",
    "ratelimitconfigs.ratelimit.solo.io":"ratelimitconfig", "wafpolicies.waf.solo.io":"wafpolicy",
    "deployments.apps":"deploy", "pods":"pod", "services":"backend:service" }[.] // .;
# rid: resource name + namespace + name → id. Cluster-scoped objects pass "" as the namespace.
def rid($rtype; $ns; $name): ($rtype | id_prefix) + ":" + (if $ns == "" then "" else $ns + "/" end) + $name;
def oid: rid(._rtype; .metadata.namespace // ""; .metadata.name);

# "<rtype> ns/name", the key ownership.jq uses → id
def own_id: split(" ") as $k | ($k[1] | split("/")) as $n | rid($k[0]; $n[0]; $n[1]);

# ── Status → ok | bad | na ──
def verdict: if length == 0 then "na" elif all(. == "True") then "ok" else "bad" end;
# .status.conditions[] of one type (or every type when $type is null)
def cond_status($type): if honor|not then "na"
  else [.status.conditions[]? | select($type == null or .type == $type) | .status] | verdict end;
# Gateway API routes: Accepted and ResolvedRefs on the parents this controller wrote.
def route_status($controller): if honor|not then "na"
  else [.status.parents[]? | select((.controllerName // "") | test($controller)) | .conditions[]?
        | select(.type == "Accepted" or .type == "ResolvedRefs") | .status] | verdict end;
# GEP-713 policies: every condition on every ancestor.
def policy_status: if honor|not then "na" else [.status.ancestors[]?.conditions[]?.status] | verdict end;
# Deployment or DaemonSet: ready and wanted pods.
def ready_count: .status.readyReplicas // .status.numberReady // 0;
def want_count: .status.replicas // .status.desiredNumberScheduled // 0;
def deploy_status: if honor|not then "na" elif ready_count == want_count and want_count > 0 then "ok" else "bad" end;
def pod_status: if honor|not then "na" elif .status.phase == "Running" then "ok" else "bad" end;

# Condition lines for the panel. The reason and message appear only when a condition isn't True.
def cond_lines($conds): if honor|not then ["(status not evaluated)"]
  else [$conds[]? | .type + "=" + .status + (if .status == "True" then "" else " — " + (.reason // "") + ": " + (.message // "") end)]
    | unique | if length == 0 then ["(none reported)"] else . end end;
def ready_text: (ready_count|tostring) + "/" + ((.status.replicas // .status.desiredNumberScheduled // .spec.replicas // 0)|tostring);
def image_tag: (.spec.template.spec.containers[0].image // "") | split("@")[0] | split("/")[-1] | split(":") | if length > 1 then last else "" end;

# ── Elements ──
# node($extra): the drawn form of an object from $snap. $extra overrides any field: always set
# role, status and detail; set root / config / aux / kindKey as products/README.md describes.
def node($extra):
  (.metadata.namespace // "") as $ns
  | {data:({ id:oid, label:.metadata.name, kind:.kind, role:"config", plane:null,
      ns:(if $ns == "" then "(cluster-scoped)" else $ns end), name:.metadata.name,
      status:"na", rtype:._rtype, loaded:"na", origin:(._source // null),
      kubectl:("kubectl get " + ._rtype + " " + .metadata.name + (if $ns == "" then "" else " -n " + $ns end) + " -o yaml"),
      detail:{} } + $extra)};
# edge: source holds the reference. $kind is the kind the ref names, for the ghost if it's missing.
# up:true marks "source attaches to target" (parentRef, targetRef): traffic reaches the target first.
def edge($source; $target; $rel; $kind): {data:{ id:("e:" + $source + ">" + $target + ">" + $rel), source:$source, target:$target, rel:$rel, refKind:$kind }};
def up_edge($source; $target; $rel; $kind): edge($source; $target; $rel; $kind) | .data.up = true;
# Collapse repeats of one edge into "rel ×N", which the page draws thicker.
def count_edges: group_by(.data.id) | map(length as $n | .[0] | .data.refCount = $n | .data.relation = .data.rel
  | if $n > 1 then .data.rel += " ×" + ($n|tostring) else . end);

# True when every pair in the selector ($sel, an object) is in the labels (input). {} selects nothing.
def matches_labels($sel): (. // {}) as $l | (($sel // {}) | length) > 0 and ($sel | to_entries | all($l[.key] == .value));

# ── ReferenceGrants ──
# Build a "crossing" for each ref that leaves its namespace, then hand them all to grants_for.
#   crossing(refs): input is the object that holds the refs; refs yields {kind, group, ns, name, id}.
#   cert_refs: a Gateway's certificates. Their id is the Gateway's own, because Secrets are never drawn.
def crossing(refs): . as $o | (.metadata.namespace // "") as $ns | refs | select(.ns != $ns)
  | {fg:($o.apiVersion | split("/")[0]), fk:$o.kind, fn:$ns, from:($o|oid), name:$o.metadata.name, to:{kind, group:(.group // ""), ns, name, id}};
def cert_refs: . as $o | .spec.listeners[]?.tls.certificateRefs[]?
  | {kind:(.kind // "Secret"), group:(.group // ""), ns:(.namespace // $o.metadata.namespace), name, id:($o|oid)};
# The grants in $snap, each with _used (the crossings it allows) and _ours. An unused grant is $me's
# unless every namespace it names holds only another product's routes or Gateways.
def grants_for($me; $crossings; $snap; $own):
  # Another product's routes can use the same grant. They count as users, but don't make it $me's.
  ([$snap[] | select(._rtype | test("^[a-z]+routes\\.gateway\\.networking\\.k8s\\.io$"))
      | select($own.routes[._rtype + " " + .metadata.namespace + "/" + .metadata.name] // [] | index($me) | not) | .metadata.namespace as $ns
      | crossing(.spec.rules[]?.backendRefs[]? | {kind:(.kind // "Service"), group:(.group // ""), ns:(.namespace // $ns), name}
          | .id = (if .kind == "Service" and .group == "" then rid("services"; .ns; .name) else null end)) | .other = true]) as $others
  | ($crossings + $others | unique | group_by(.to.ns) | map({key:.[0].to.ns, value:.}) | from_entries) as $cross
  | (reduce ($snap[] | (._rtype + " " + (.metadata.namespace // "") + "/" + .metadata.name) as $k
        | if $own.routes[$k] then [.kind + " " + .metadata.namespace, ($own.routes[$k] | index($me) != null)]
          elif ._rtype == "gateways.gateway.networking.k8s.io" then ["Gateway " + .metadata.namespace, $own.gateways[.metadata.namespace + "/" + .metadata.name] == $me]
          else empty end) as $x ({}; .[$x[0]][$x[1]|tostring] = true)) as $nsUse
  | [ $snap[] | select(._rtype == "referencegrants.gateway.networking.k8s.io") | . as $g
      | [($cross[.metadata.namespace] // [])[] | . as $c
          | select(any($g.spec.from[]?; .group == $c.fg and .kind == $c.fk and .namespace == $c.fn)
               and any($g.spec.to[]?; (.group // "") == $c.to.group and .kind == $c.to.kind and (.name == null or .name == $c.to.name)))] as $used
      | [.spec.from[]? | if .group == "gateway.networking.k8s.io" then $nsUse[.kind + " " + .namespace] // {} else {other:.group} end] as $from
      | . + {_used:$used, _ours:any($used[]; .other|not), _named:any($from[]; .["true"]),
             _foreign:any($from[]; (.["false"] and (.["true"]|not)) or (.other and (.other | contains($me) | not)))} ];
# A grant names namespaces, not routes, so the panel lists the routes it allows and .uses lets the page highlight them.
def grant_fields: ._used as $u | {role:"grant", config:true, uses:[$u[] | select(.to.id) | {from, to:.to.id}] | unique,
  detail:{from:[.spec.from[]? | "any " + .kind + " in " + .namespace], to:[.spec.to[]? | .kind + " " + (.name // "(any)")],
    "used by":([$u[] | .fk + " " + .fn + "/" + .name + " → " + .to.kind + " " + .to.name] | unique
      | if . == [] then ["nothing"] elif length > 20 then .[:20] + ["… and " + (length - 20 | tostring) + " more"] else . end)}};
def grant_edges: . as $g | [._used[].to | select(.id) | {id, kind}] | unique[] | up_edge($g|oid; .id; "permits"; .kind);
def bare_grant: del(._used, ._ours, ._named, ._foreign);
