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
def deploy_status: if honor|not then "na"
  elif (.status.readyReplicas // 0) == (.status.replicas // 0) and (.status.replicas // 0) > 0 then "ok" else "bad" end;
def pod_status: if honor|not then "na" elif .status.phase == "Running" then "ok" else "bad" end;

# Condition lines for the panel. The reason and message appear only when a condition isn't True.
def cond_lines($conds): if honor|not then ["(status not evaluated)"]
  else [$conds[]? | .type + "=" + .status + (if .status == "True" then "" else " — " + (.reason // "") + ": " + (.message // "") end)]
    | unique | if length == 0 then ["(none reported)"] else . end end;
def ready_text: ((.status.readyReplicas // 0)|tostring) + "/" + ((.status.replicas // .spec.replicas // 0)|tostring);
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
