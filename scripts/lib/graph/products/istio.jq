# istio.jq — the Istio model for `solomog graph`: gateways, routing, and policies. See README.md.
#
#   istiod → Gateway → VirtualService → DestinationRule → Service or ServiceEntry → workload ← policy
#
# istiod is the root: it configures every proxy, so whatever applies without a gateway (mesh routing,
# a DestinationRule on its own, a policy for a whole namespace) hangs from it. When a file render has
# no istiod, those objects are the roots.
include "common";
$snap[0] as $snap | $own[0] as $own
| ($snap | group_by(._rtype) | map({key:.[0]._rtype, value:.}) | from_entries) as $by
| def of($t): $by[$t] // [];
  # Deployments and DaemonSets, which run the same way as far as a selector is concerned.
  def runs: of("deployments.apps") + of("daemonsets.apps"); def is_run: .kind == "Deployment" or .kind == "DaemonSet";
  def ns: .metadata.namespace // "";
  def key: ns + "/" + .metadata.name;
  def by_ns: group_by(ns) | map({key:(.[0]|ns), value:.}) | from_entries;
  def GWAPI: "gateways.gateway.networking.k8s.io";
  def LSET: "listenersets.gateway.networking.k8s.io";
  def GW: "gateways.networking.istio.io";
  def VS: "virtualservices.networking.istio.io";
  def SE: "serviceentries.networking.istio.io";
  def GWNAME: "gateway.networking.k8s.io/gateway-name";

  [runs[] | select(.metadata.labels.app == "istiod" or (.metadata.name | test("^istiod(-|$)")))] as $istiods
| (($istiods|length) == 0) as $rootless
# The root namespace is a mesh setting in a ConfigMap, which graph doesn't read. It defaults to istiod's.
| ($istiods[0] | if . then ns else "istio-system" end) as $rootns
| (of("services") | map({key:key, value:.}) | from_entries) as $svcs
| of(SE) as $ses
| ([$ses[] | . as $o | .spec.hosts[]? | {host:., ns:($o|ns), id:($o|oid)}] | group_by(.host) | map({key:.[0].host, value:.}) | from_entries) as $seHosts
| ([$seHosts | to_entries[] | select(.key|startswith("*.")) | {suffix:.key[1:], refs:.value}] | sort_by(-(.suffix|length))) as $seWild

# ── Hosts. Istio expands a name without dots in the object's own namespace. Any other name is taken
# as it is, so "web.shop" is an outside host, not Service web in namespace shop.
| def svc_ref($h; $ns): if $h | startswith("*") then null elif $h | contains(".") | not then {ns:$ns, name:$h}
    else ($h | capture("^(?<name>[^.]+)\\.(?<ns>[^.]+)\\.svc\\.[^.]")) // null end;
  def nearest($ns): first(.[] | select(.ns == $ns)) // .[0] | .id;
  # host_id: the Service, else the ServiceEntry (exact host, then the longest wildcard), else the id of what's missing.
  def host_id($h; $ns): svc_ref($h; $ns) as $s
    | if $s and $svcs[$s.ns + "/" + $s.name] then rid("services"; $s.ns; $s.name)
      elif $seHosts[$h] then $seHosts[$h] | nearest($ns)
      else (first($seWild[] | select(.suffix as $x | $h | endswith($x))) | .refs | nearest($ns))
        // (if $s then rid("services"; $s.ns; $s.name) else rid(SE; $ns; $h) end) end;
  def host_kind: if startswith("backend:service:") then "Service" else "ServiceEntry" end;
  ([$ses[] | {key:oid, value:true}] + [$svcs[] | {key:oid, value:true}] | from_entries) as $hostExists

# ── Workloads. A policy or Gateway selector matches pod labels. Its workload is the Deployment or
# DaemonSet, or one pod for each other owner, such as a StatefulSet.
| (runs | by_ns) as $depsNs | (of("pods") | by_ns) as $podsNs
| def plabels: if is_run then .spec.template.metadata.labels elif .kind == "WorkloadEntry" then .spec.labels
    elif .kind == "WorkloadGroup" then .spec.metadata.labels else .metadata.labels end;
  def matching($sel; $ns):   # $ns null is every namespace
    [(if $ns == null then runs else $depsNs[$ns] // [] end)[] | select(plabels | matches_labels($sel))] as $d
    | [(if $ns == null then of("pods") else $podsNs[$ns] // [] end)[] | select(plabels | matches_labels($sel))
       | . as $pod | (.metadata.ownerReferences[0] // {}) as $own1
       | select(($d|length) == 0 or ($own1.kind != "ReplicaSet" and (any($d[]; .kind == "DaemonSet" and .metadata.name == $own1.name and ns == ($pod|ns)) | not)))] as $p
    | $d + ($p | group_by([ns, .metadata.ownerReferences[0].name // .metadata.name]) | map(.[0] + {_pods:length}));
  def sel_text: to_entries | map(.key + "=" + (.value|tostring)) | join(",");
  # What a selector that matches nothing points at: a ghost named after the selector.
  def no_match($sel; $ns): rid("deployments.apps"; $ns; $sel | sel_text);

# ── Which istiod: an object with a revision label belongs to that revision, any other to all of them.
  def readers: (.metadata.labels["istio.io/rev"] // null) as $rev
    | [$istiods[] | select(.metadata.labels["istio.io/rev"] == $rev)] | if length > 0 then . else $istiods end;
  def from_istiod($rel): . as $o | readers[] | edge(oid; $o|oid; $rel; $o.kind);

# ── Gateways ──
  of(GW) as $gws
| [of(GWAPI)[] | select($own.gateways[key] == "istio")] as $kgws
| ([$gws[] | . as $g | (.spec.selector // {}) as $sel | select($sel != {}) | {g:$g, sel:$sel, w:matching($sel; null)}]) as $gwSel
| [$gwSel[] | . as $x | if (.w|length) == 0 then edge($x.g|oid; no_match($x.sel; $x.g|ns); "selector"; "Deployment")
     else .w[] | edge($x.g|oid; oid; "selector"; .kind) end] as $gwEdges
| [$kgws[] | . as $g | {g:$g, w:matching({(GWNAME):$g.metadata.name}; ns)}] as $kgwSel
| ([$gwSel[].w[], $kgwSel[].w[]] | unique_by(oid)) as $gwWork
| [$gwWork[] | select(is_run) | . as $d | ($podsNs[ns] // [])[] | select(.metadata.labels | matches_labels($d.spec.selector.matchLabels)) | {d:$d, p:.}] as $gwPods

# ── Gateway API routes and listener sets ──
| [of(LSET)[] | select($own.gateways[(.spec.parentRef.namespace // ns) + "/" + (.spec.parentRef.name // "")] == "istio")] as $lsets
| ([of(LSET)[] | {key:key, value:"other"}] + [$lsets[] | {key:key, value:"istio"}] | from_entries) as $lsetOwner
| [$snap[] | select(($own.routes[._rtype + " " + key] // []) | index("istio"))] as $routes
| def is_gamma: any(.spec.parentRefs[]?; .kind == "Service" or .kind == "ServiceEntry");
  def backend_id($ns): (.namespace // $ns) as $n | (.kind // "Service") as $k
    | if $k == "Service" and (.group // "") == "" then rid("services"; $n; .name)
      elif $k == "ServiceEntry" then rid(SE; $n; .name)
      elif $k == "Hostname" then host_id(.name; $n) else null end;
  [$routes[] | . as $r | ns as $ns
    | (.spec.parentRefs[]? | (.namespace // $ns) as $n | (.kind // "Gateway") as $k
        | if $k == "Gateway" then select(($own.gateways[$n + "/" + .name] // "istio") == "istio") | up_edge($r|oid; rid(GWAPI; $n; .name); "parentRef"; $k)
          elif $k == "ListenerSet" then select(($lsetOwner[$n + "/" + .name] // "istio") == "istio") | up_edge($r|oid; rid(LSET; $n; .name); "parentRef"; $k)
          elif $k == "Service" then up_edge($r|oid; rid("services"; $n; .name); "parentRef"; $k)
          elif $k == "ServiceEntry" then up_edge($r|oid; rid(SE; $n; .name); "parentRef"; $k) else empty end),
      (.spec.rules[]? | (.backendRefs[]? | {b:., rel:"backendRef"}), (.filters[]?.requestMirror.backendRef? | values | {b:., rel:"mirror"})
        | .rel as $rel | .b | backend_id($ns) as $id | select($id) | edge($r|oid; $id; $rel; $id|host_kind))]
  + [$lsets[] | . as $l | up_edge(oid; rid(GWAPI; $l.spec.parentRef.namespace // ns; $l.spec.parentRef.name); "parentRef"; "Gateway")]
  | count_edges as $routeEdges

# ── ReferenceGrants that Gateway API routes and Gateways need ──
| def cross_refs: . as $r | ns as $ns
    | if .kind == "Gateway" then cert_refs
      else .spec.rules[]? | (.backendRefs[]?, (.filters[]?.requestMirror.backendRef? | values)) | select((.kind // "Service") != "Hostname")
        | {kind:(.kind // "Service"), group:(.group // ""), ns:(.namespace // $ns), name, id:backend_id($ns)} end;
  grants_for("istio"; [($kgws[], $routes[]) | crossing(cross_refs)]; $snap; $own) as $allGrants
| [$allGrants[] | select(._ours or ._named)] as $grants

# ── Waypoints. Services, ServiceEntries, and pods name theirs in a label. A namespace can too, but graph
# doesn't read namespaces, so the panel says so.
| def waypoint: . as $o | (if is_run then plabels else .metadata.labels end) // {}
    | .["istio.io/use-waypoint"] as $w | select($w and $w != "none") | (.["istio.io/use-waypoint-namespace"] // ($o|ns)) as $n
    | select(($own.gateways[$n + "/" + $w] // "istio") == "istio") | {o:$o, id:rid(GWAPI; $n; $w)};
  [($svcs[], $ses[], runs[]) | waypoint] as $wp
| [$wp[] | up_edge(.o|oid; .id; "use-waypoint"; "Gateway")] as $wpEdges

# ── DestinationRules. Istio uses the ones in the caller's namespace, else the Service's, else the
# root namespace. A wildcard host covers many Services, so it's drawn as a scope, like a policy.
| [of("destinationrules.networking.istio.io")[] | . + {_to:(.spec.host as $h | if ($h|startswith("*")) and ($seHosts[$h]|not) then null else host_id($h; ns) end)}] as $drs
| ([$drs[] | select(._to)] | group_by(._to) | map({key:.[0]._to, value:.}) | from_entries) as $drFor
| def visible($nss): ns as $n | (.spec.exportTo // []) | length == 0 or any(.[]; . == "*" or (. as $e | $nss | index(if $e == "." then $n else $e end)));
  def rules_for($id; $nss): [($drFor[$id] // [])[] | select(visible($nss))] as $c
    | ($id | ltrimstr("backend:service:") | ltrimstr("serviceentry:") | split("/")[0]) as $home
    | first(($nss[], $home, $rootns) as $n | [$c[] | select(ns == $n)] | select(length > 0)) // [];

# ── VirtualServices ──
  def refs($r): $r.route[]? | {d:.destination, w:(if ($r.route|length) > 1 then .weight else null end), rel:"route"};
  def dests: (.spec.http[]? | . as $r | refs($r), ((.mirror, .mirrors[]?.destination) | values | {d:., w:null, rel:"mirror"})),
             ((.spec.tcp[]?, .spec.tls[]?) as $r | refs($r));
  def gw_ref($ns): if contains("/") then split("/") | {ns:(if .[0] == "." then $ns else .[0] end), name:.[1]} else svc_ref(.; $ns) // {ns:$ns, name:.} end;
  # No hosts means it's a delegate: it applies only through the VirtualService that names it.
  def bound: if (.spec.hosts // []) == [] then [] elif (.spec.gateways // []) == [] then ["mesh"] else .spec.gateways end;
  [of(VS)[] | ns as $ns | bound as $b | [$b[] | select(. != "mesh") | gw_ref($ns)] as $g
    | {o:., mesh:($b|index("mesh") != null), gws:$g,
       to:[dests | select(.d.host) | host_id(.d.host; $ns) as $id | . + {id:$id, drs:rules_for($id; [$ns] + ($g|map(.ns)) | unique)}]}] as $vss
# "v1 80% · v2 20%": the subsets and weights that take this edge, over all rules.
| def dest_label: [.[] | [(.d.subset // empty), (if .w != null then (.w|tostring) + "%" else empty end)] | join(" ") | select(. != "")]
    | reduce .[] as $l ([]; if index($l) then . else . + [$l] end) | if length > 3 then .[:3] + ["…"] else . end | join(" · ");
  [$vss[] | .o as $o | .to[] | . as $t | if (.drs|length) > 0 then .drs[] | $t + {at:oid, k:"DestinationRule"} else $t + {at:$t.id, k:($t.id|host_kind)} end
    | . + {from:($o|oid)}]
  | group_by([.from, .at, .rel]) | map(. as $g | .[0] | edge(.from; .at; .rel; .k) | .data.relation = .data.rel | .data.refCount = ($g|length)
      | ($g|dest_label) as $l | .data.rel = (if $l != "" then (if $g[0].rel == "mirror" then "mirror " else "" end) + $l
          elif ($g|length) > 1 then .data.rel + " ×" + ($g|length|tostring) else .data.rel end)) as $destEdges
| [$vss[] | .o as $o | .gws[] | up_edge($o|oid; rid(GW; .ns; .name); "gateways"; "istio/Gateway")] as $bindEdges
| ([$vss[].o | . as $o | .spec.http[]?.delegate | values | edge($o|oid; rid(VS; .namespace // ($o|ns); .name); "delegate"; "istio/VirtualService")] | count_edges) as $delegateEdges
| ($destEdges | map({key:.data.target, value:true}) | from_entries) as $routed
# With no VirtualService, a DestinationRule still applies to every sidecar that calls its host, but
# subsets do nothing until something routes to them.
| [$drs[] | oid as $id | . + {_mesh:($routed[$id] != true and (._to == null or ($hostExists[._to] and .spec.trafficPolicy != null)))}] as $drs
| [$drs[] | select(._to) | edge(oid; ._to; "host"; ._to|host_kind)] as $hostEdges

# ── Policies ──
| [$snap[] | select(._rtype | test("^(sidecars|envoyfilters|proxyconfigs)\\.networking\\.istio\\.io$|\\.(security|telemetry|extensions)\\.istio\\.io$")),
   # This one is shared by every Gateway API product. It's Istio's when istiod wrote its status.
   (of("backendtlspolicies.gateway.networking.k8s.io")[] | select(any(.status.ancestors[]?; (.controllerName // "") | test("^istio\\.io/"))))
   | ns as $ns | . as $p
   | ([.spec.targetRef | values] + (.spec.targetRefs // [])) as $refs
   | (.spec.selector.matchLabels // .spec.workloadSelector.labels // {}) as $sel
   | if ($refs|length) > 0 then {o:$p, by:"targetRef", refs:$refs,
         to:[$refs[] | (.namespace // $ns) as $n | {kind, id:({Gateway:rid(GWAPI; $n; .name), GatewayClass:rid("gatewayclasses.gateway.networking.k8s.io"; ""; .name),
               Service:rid("services"; $n; .name), ServiceEntry:rid(SE; $n; .name)}[.kind] // null)} | select(.id)]}
     elif $sel != {} then
       # In the root namespace a selector matches pods everywhere, except for these two kinds.
       matching($sel; if $ns == $rootns and (.kind | . != "Sidecar" and . != "ProxyConfig") then null else $ns end) as $w
       | [of("workloadentries.networking.istio.io")[] | select(ns == $ns and (plabels | matches_labels($sel)))] as $we
       | {o:$p, by:"selector", sel:$sel, w:$w, dead:($w + $we == []),
          to:(if $w + $we == [] then [{kind:"Deployment", id:no_match($sel; $ns)}] else [($w + $we)[] | {kind, id:oid}] end)}
     else {o:$p, by:"scope", to:[]} end] as $pols
| [$pols[] | .by as $by | .o as $o | .to[] | up_edge($o|oid; .id; $by; .kind)] as $polEdges
| def scope: if .o.metadata.namespace == $rootns then "whole mesh" else "namespace " + .o.metadata.namespace end;

# ── Workloads that something points at, placed under the Services already in the picture that select
# them. One with no such Service goes under istiod, which configures its proxy.
  ([$pols[].w // [] | .[]] + [$wp[].o | select(is_run)] | unique_by(oid)
    | . - $gwWork | map(select(oid as $id | any($gwWork[]; oid == $id) | not))) as $work
| (of("workloadentries.networking.istio.io") + of("workloadgroups.networking.istio.io")) as $vms
| ([$routeEdges[], $wpEdges[], $destEdges[], $hostEdges[], $polEdges[] | .data | .source, .target | select(startswith("backend:service:")) | ltrimstr("backend:service:")]
    | unique | [.[] | $svcs[.] | values] | by_ns) as $drawnSvcs
| ($ses | by_ns) as $seNs
| [($work[], $vms[]) | . as $w | plabels as $l
    | {w:$w, by:[(($drawnSvcs[ns] // [])[] | select(.spec.selector as $s | $l | matches_labels($s))),
                 (if .kind | startswith("Workload") then ($seNs[ns] // [])[] | select(.spec.workloadSelector.labels as $s | $l | matches_labels($s)) else empty end)]}] as $placed
| [$placed[] | .w as $w | .by[] | edge(oid; $w|oid; "selects"; $w.kind)] as $selectEdges
| ([$destEdges[], $hostEdges[], $routeEdges[], $wpEdges[], $polEdges[] | .data | .source, .target] | map({key:., value:true}) | from_entries) as $linked

# What hangs from istiod.
| [($vss[] | select(.mesh) | .o), ($drs[] | select(._mesh)), ($ses[] | select($linked[oid]|not)), ($routes[] | select(is_gamma))] as $mesh
| [$placed[] | select(.by == []) | .w] as $loose
| [$pols[] | select(.by == "scope") | .o] as $scoped
| ([$gws[], $kgws[], $mesh[], $loose[], $scoped[] | {key:oid, value:true}] | from_entries) as $top
| def root: $rootless and ($top[oid] // false);

# ── Panel text ──
  def lines(f): [f] | if length == 0 then null else . end;
  def conds: if (.status.conditions // []) == [] then null else cond_lines(.status.conditions) end;
  def messages: lines(.status.validationMessages[]? | (.type.code // "") + " " + (.level // "") + " " + (.type.name // ""));
  def exported: if (.spec.exportTo // []) == [] then "every namespace" else .spec.exportTo | map(if . == "." then "this namespace" else . end) | join(", ") end;
  def policy_text: .kind as $k | .spec as $s
    | if $k == "PeerAuthentication" then $s.mtls.mode // "mode inherited"
      elif $k == "AuthorizationPolicy" then ($s.action // "ALLOW") as $a | ($s.rules // []) as $r
        | if $r == [] then (if $a == "ALLOW" then "ALLOW nothing" else $a + ", no rules" end) else $a + (if $r|any(. == {}) then " everything" else "" end) end
      elif $k == "RequestAuthentication" then "JWT"
      elif $k == "Telemetry" then [("accessLogging", "metrics", "tracing") | select($s[.])] | join(", ")
      elif $k == "EnvoyFilter" then [$s.configPatches[]?.applyTo] | unique | join(", ")
      elif $k == "WasmPlugin" then $s.phase // ""
      elif $k == "Sidecar" then (if $s.egress then "limits egress" else "" end) else "" end;
  def from_text: [.source | to_entries[] | .key + " " + (.value|join(", "))] | join("; ");
  def to_text: [.operation | to_entries[] | .key + " " + (.value|join(", "))] | join("; ");
  def rule_text: [(if .from then "from " + ([.from[]|from_text]|join(" or ")) else empty end), (if .to then "to " + ([.to[]|to_text]|join(" or ")) else empty end),
      (.when[]? | "when " + .key + " " + (if .values then "is " + (.values|join(", ")) else "isn't " + ((.notValues // [])|join(", ")) end))]
    | if length == 0 then "any request" else join(", ") end;
  def policy_detail: .spec as $s | .kind as $k
    | { mode:(if $k == "PeerAuthentication" then policy_text else null end),
        "port modes":lines($s.portLevelMtls // {} | to_entries[] | .key + " " + (.value.mode // "UNSET")),
        action:(if $k == "AuthorizationPolicy" then $s.action // "ALLOW" else null end),
        rules:(if $k == "AuthorizationPolicy" then [$s.rules[]?|rule_text] | if length == 0 then ["(none, so an ALLOW policy denies every request)"] else . end else null end),
        provider:$s.provider.name,
        issuers:lines($s.jwtRules[]? | .issuer + (if .jwksUri then " (" + .jwksUri + ")" else "" end)),
        settings:(if $k == "Telemetry" then policy_text else null end),
        egress:(if $k == "Sidecar" then lines($s.egress[]?.hosts[]?) else null end),
        "outbound traffic":(if $k == "Sidecar" then $s.outboundTrafficPolicy.mode else null end),
        patches:lines($s.configPatches[]? | (.patch.operation // "") + " " + (.applyTo // "") + (if .match.context then " in " + .match.context else "" end)),
        image:$s.url, phase:$s.phase, concurrency:$s.concurrency, "pull secret":$s.imagePullSecret } | with_entries(select(.value != null and .value != ""));
  def dest_text: .destination.host + (if .destination.subset then " subset " + .destination.subset else "" end) + (if .destination.port.number then ":" + (.destination.port.number|tostring) else "" end);
  def uri_text: if .uri then .uri | to_entries[0] | .key + " " + .value else "any path" end
      + (if .headers then " with header " + (.headers|keys|join(", ")) else "" end) + (if .sourceLabels then " from " + (.sourceLabels|sel_text) else "" end);
  def http_text: (if .name then .name + ": " else "" end) + (if .match then [.match[]|uri_text]|join(" or ") else "everything else" end) + " → "
      + (if .redirect then "redirect" elif .directResponse then "status " + (.directResponse.status|tostring) elif .delegate then "VirtualService " + (.delegate.namespace // "") + "/" + .delegate.name
         else [.route[]? | dest_text + (if .weight then " " + (.weight|tostring) + "%" else "" end)] | join(", ") end)
      + ([(if .timeout then "timeout " + .timeout else empty end), (if .retries then "retries " + (.retries.attempts|tostring) else empty end), (if .fault then "fault injection" else empty end)]
         | if length > 0 then " (" + join(", ") + ")" else "" end);
  def traffic: to_entries | map(if .key == "tls" then "tls " + (.value.mode // "") elif .key == "loadBalancer" then "loadBalancer " + (.value.simple // "custom") else .key end) | join(", ");
  def work_detail: if is_run then {ready:ready_text, labels:(plabels|sel_text)}
    else {phase:.status.phase, owner:((.metadata.ownerReferences[0] // {}) | [.kind, .name] | map(values) | join("/")),
          "pods selected":(._pods // 1 | tostring)} end;
  def work_node($role): node({role:$role, status:(if is_run then deploy_status else pod_status end), detail:work_detail});
  # Pods in the mesh, by namespace. A pod whose only container is the proxy is a gateway, not a sidecar.
  def membership: [of("pods")[] | select(.status.phase != "Succeeded" and .status.phase != "Failed")
      | (if [.spec.containers[]?.name] == ["istio-proxy"] then "gateway" elif any(.spec.containers[]?, .spec.initContainers[]?; .name == "istio-proxy") then "sidecar"
         elif .metadata.annotations["ambient.istio.io/redirection"] == "enabled" or .metadata.labels["istio.io/dataplane-mode"] == "ambient" then "ambient" else empty end) as $m
      | {ns:ns, m:$m}] | group_by(.ns) | map(.[0].ns + ": " + (group_by(.m) | map((length|tostring) + " " + .[0].m) | join(", ")));

# ── Nodes ──
  ([$kgws[].spec.gatewayClassName] + [$pols[].refs // [] | .[] | select(.kind == "GatewayClass") | .name] | unique) as $usedClasses
| [of("gatewayclasses.gateway.networking.k8s.io")[] | select($own.classes[.metadata.name] == "istio")] as $ourClasses
| [$ourClasses[] | select(.metadata.name as $n | $usedClasses | index($n))] as $classes
| ([$svcs[] | select(.metadata.labels["istio.io/use-waypoint"])] | length) as $wpCount
| [ $istiods[], $gws[], $kgws[], $classes[], $lsets[], $routes[], ($vss[]|.o), $drs[], $ses[], $vms[], ($pols[]|.o), $gwWork[], ($gwPods[]|.p), $work[], ($grants[]|bare_grant) ] as $drawn
| { edition:(if any($istiods[]; .spec.template.spec.containers[0].image // "" | test("solo")) then "solo" else "community" end),
    version:([$istiods[]|image_tag] | unique | join(", ")),
    skipped:([$ourClasses[] | select(.metadata.name as $n | $usedClasses | index($n) | not) | "GatewayClass"]
      + [$allGrants[] | select((._ours or ._named) | not) | "ReferenceGrant (for no route or Gateway of Istio's)"]),
    objs:([$drawn[] | {key:oid, value:del(._pods, ._to, ._mesh)}] | from_entries),
    elements:(
      [$istiods[] | node({role:"controlplane", plane:"control", root:true, status:deploy_status,
        detail:{ready:ready_text, version:image_tag, revision:(.metadata.labels["istio.io/rev"] // "default"), "root namespace":$rootns,
          "pods in the mesh":(membership | if length == 0 then ["(none found)"] else . end),
          "ztunnel pods":([of("pods")[] | select(.metadata.labels.app == "ztunnel")] | length | if . == 0 then null else tostring end)}})]
      + [$gws[] | node({role:"dataplane", plane:"data", kindKey:"istio/Gateway", root:root, status:cond_status(null),
        detail:{selector:((.spec.selector // {}) | if . == {} then "(none: every proxy)" else sel_text end),
          servers:[.spec.servers[]? | (.port.protocol // "?") + "/" + (.port.number|tostring) + " (" + ((.hosts // [])|join(", ")) + ")" + (if .tls.mode then " " + .tls.mode else "" end)],
          "TLS secrets":lines(.spec.servers[]?.tls | values | .credentialName, .credentialNames[]? | values), messages:messages, conditions:conds}})]
      + [$kgws[] | (.spec.gatewayClassName == "istio-waypoint") as $isWp | node({role:"dataplane", plane:"data", root:root, status:cond_status("Programmed"),
        label:(.metadata.name + (if $isWp then "\nwaypoint" else "" end)),
        detail:{class:.spec.gatewayClassName, address:(if honor then .status.addresses[0].value // "-" else "-" end),
          "waypoint for":(if $isWp then .metadata.labels["istio.io/waypoint-for"] // "service" else null end),
          note:(if $isWp then "Services enrolled by a namespace label aren't shown. Graph doesn't read namespaces." else null end),
          listeners:[.spec.listeners[]? | .protocol + "/" + (.port|tostring) + " (" + (.hostname // "*") + ")"],
          "TLS secrets":lines(.spec.listeners[]?.tls.certificateRefs[]?.name), conditions:cond_lines(.status.conditions)}})]
      + [$classes[] | node({role:"class", status:cond_status("Accepted"), detail:{controllerName:.spec.controllerName, conditions:cond_lines(.status.conditions)}})]
      + [$lsets[] | node({role:"route", config:true, status:cond_status(null),
        detail:{parent:.spec.parentRef.name, listeners:[.spec.listeners[]? | .protocol + "/" + (.port|tostring) + " (" + (.hostname // "*") + ")"], conditions:cond_lines(.status.conditions)}})]
      + [$routes[] | . as $r | node({role:"route", config:true, root:root, status:route_status("^istio\\.io/"),
        detail:{hostnames:((.spec.hostnames // []) | if length == 0 then ["*"] else . end), paths:([.spec.rules[]?.matches[]?.path.value | values] | unique),
          backends:lines(.spec.rules[]?.backendRefs[]? | (.namespace // ($r|ns)) + "/" + .name + (if .weight then " weight " + (.weight|tostring) else "" end)),
          "backends not drawn":lines(.spec.rules[]?.backendRefs[]? | select(backend_id($r|ns)|not) | (.kind // "") + " " + .name),
          conditions:cond_lines([.status.parents[]? | select((.controllerName // "") | test("^istio\\.io/")) | .conditions[]?])}})]
      + [$vss[] | . as $v | .o | node({role:"route", config:true, root:root, kindKey:"istio/VirtualService", status:cond_status(null),
        detail:{hosts:((.spec.hosts // []) | if length == 0 then ["(none: a delegate)"] else . end), gateways:bound,
          "HTTP rules":lines(.spec.http[]?|http_text),
          "TCP and TLS rules":lines((.spec.tcp[]?, .spec.tls[]?) | [.route[]?|dest_text] | join(", ")),
          "missing subsets":([$v.to[] | select(.d.subset) | .d.subset as $s | select(any(.drs[].spec.subsets[]?; .name == $s) | not) | $s + " of " + .d.host] | unique | if length == 0 then null else . end),
          "visible in":exported, messages:messages, conditions:conds}})]
      + [$drs[] | node({role:"config", config:true, root:root, status:cond_status(null),
        label:(.metadata.name + (if ._to == null then "\n" + .spec.host else "" end)),
        detail:{host:.spec.host, subsets:[.spec.subsets[]? | .name + " (" + ((.labels // {})|sel_text) + ")" + (if .trafficPolicy then ": " + (.trafficPolicy|traffic) else "" end)],
          "traffic policy":(if .spec.trafficPolicy then .spec.trafficPolicy|traffic else "(none)" end),
          "TLS secret":.spec.trafficPolicy.tls.credentialName, "applies to clients":(.spec.workloadSelector.matchLabels // null | if . then sel_text else null end),
          "visible in":exported, messages:messages, conditions:conds}})]
      + [$ses[] | node({role:"external", root:root, status:cond_status(null),
        detail:{hosts:(.spec.hosts // []), location:(.spec.location // "MESH_EXTERNAL"), resolution:(.spec.resolution // "NONE"),
          ports:[.spec.ports[]? | (.protocol // "") + "/" + (.number|tostring)], endpoints:lines(.spec.endpoints[]?.address | values),
          "visible in":exported, conditions:conds}})]
      + [$vms[] | node({role:"workload", root:root, status:cond_status(null),
        detail:{address:(.spec.address // .spec.template.address // null), labels:((plabels // {})|sel_text), "service account":(.spec.serviceAccount // .spec.template.serviceAccount // null), conditions:conds}})]
      + [$pols[] | . as $p | scope as $scope | .o | policy_text as $text
        | node({role:"policy", root:root, config:($p.dead // false), status:(if .status.ancestors then policy_status else cond_status(null) end),
          label:([.metadata.name, ([$text, (if $p.by == "scope" then $scope else empty end)] | map(select(. != "")) | join(", "))] | map(select(. != "")) | join("\n")),
          detail:({covers:(if $p.by == "scope" then $scope elif $p.by == "selector" then "workloads with " + ($p.sel|sel_text) + (if $p.dead then " (none found)" else "" end)
              else [$p.refs[] | .kind + " " + .name] | join(", ") end)} + policy_detail + {messages:messages, conditions:conds})})]
      + [$gwWork[] | work_node("dataplane")]
      + [$gwPods[] | .p | node({role:"dataplane", plane:"data", status:pod_status, detail:{phase:.status.phase, node:(.spec.nodeName // "-")}})]
      + [$work[] | . as $w | work_node("workload") | .data.root = ($w|root)]
      + [$grants[] | grant_fields as $f | bare_grant | node($f)]
      # ── Edges ──
      + [$grants[] | grant_edges]
      + [($gws[], $kgws[]) | from_istiod("manages")]
      + [$kgws[] | edge(oid; rid("gatewayclasses.gateway.networking.k8s.io"; ""; .spec.gatewayClassName); "gatewayClassName"; "GatewayClass")]
      + [$classes[] as $c | $istiods[] | edge($c|oid; oid; "controllerName"; "Deployment")]
      + [$kgwSel[] | .g as $g | .w[] | edge($g|oid; oid; if .kind == "Pod" then "pod" else "deploys" end; .kind)]
      + [$gwPods[] | edge(.d|oid; .p|oid; "pod"; "Pod")]
      + [$mesh[] | from_istiod("mesh")]
      + [$loose[] | from_istiod("config")]
      + [$scoped[] | . as $p | readers[] | up_edge($p|oid; oid; if ($p|ns) == $rootns then "mesh policy" else "namespace policy" end; "Deployment")]
      + $gwEdges + $bindEdges + $delegateEdges + $destEdges + $hostEdges + $routeEdges + $wpEdges + $selectEdges + $polEdges
      | unique_by(.data.id)) }
