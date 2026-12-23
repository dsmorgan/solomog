# kgateway.jq — kgateway (Solo Enterprise and open source) as Cytoscape nodes and edges.
# See README.md for the contract and common.jq for the helpers.
#
#   GatewayClass → controller → Gateway → route → child route → Service or Backend
#
# Policies hang off what they target, and the objects a policy names (GatewayExtension, AuthConfig,
# RateLimitConfig, WAFPolicy) hang off the policy.

include "common";

def gwapi: "gateway.networking.k8s.io";
def me: "kgateway";
def key: (.metadata.namespace // "") + "/" + .metadata.name;
def rkey: ._rtype + " " + key;
def lbl($l): (.metadata.labels // {})[$l];

# Kinds a ref can name → resource name. A kind that isn't here gets a panel line and no edge: the
# snapshot doesn't hold it, so drawing it would claim that it's missing.
def ref_rtype($group; $kind):
  { "/Service":"services", "gateway.kgateway.dev/Backend":"backends.gateway.kgateway.dev",
    "enterprisekgateway.solo.io/EnterpriseKgatewayDestinationSelector":"enterprisekgatewaydestinationselectors.enterprisekgateway.solo.io",
    "gateway.networking.k8s.io/Gateway":"gateways.gateway.networking.k8s.io",
    "gateway.networking.k8s.io/ListenerSet":"listenersets.gateway.networking.k8s.io",
    "gateway.networking.k8s.io/HTTPRoute":"httproutes.gateway.networking.k8s.io",
    "gateway.networking.k8s.io/GRPCRoute":"grpcroutes.gateway.networking.k8s.io",
    "gateway.networking.k8s.io/TCPRoute":"tcproutes.gateway.networking.k8s.io",
    "gateway.networking.k8s.io/TLSRoute":"tlsroutes.gateway.networking.k8s.io",
    "gateway.kgateway.dev/DirectResponse":"directresponses.gateway.kgateway.dev",
    "gateway.kgateway.dev/TrafficPolicy":"trafficpolicies.gateway.kgateway.dev",
    "gateway.kgateway.dev/GatewayParameters":"gatewayparameters.gateway.kgateway.dev",
    "enterprisekgateway.solo.io/EnterpriseKgatewayTrafficPolicy":"enterprisekgatewaytrafficpolicies.enterprisekgateway.solo.io",
    "enterprisekgateway.solo.io/EnterpriseKgatewayParameters":"enterprisekgatewayparameters.enterprisekgateway.solo.io"
  }[(if $group == "core" then "" else $group end) + "/" + $kind];

# ref($ns; $group; $kind): a reference with its defaults filled in → {rtype, id, kind, ns, name}
def ref($ns; $group; $kind):
  (.kind // $kind) as $k | (.group // $group) as $g | (.namespace // $ns) as $n
  | ref_rtype($g; $k) as $t | {rtype:$t, kind:$k, group:$g, ns:$n, name, id:(if $t then rid($t; $n; .name) else null end)};

def is_delegation: (.kind // "") == "HTTPRoute" or (.group // "") == "delegation.kgateway.dev";

# Objects a policy, extension or backend names anywhere in its spec → {via, id, kind, ...}.
# via is the feature that holds the ref ("extProc", "entJWT", "accessLog"), because "backendRef"
# says nothing about why a policy points at a Service.
def spec_refs:
  .metadata.namespace as $ns | .spec // {} | . as $s
  | [paths(objects)] | .[] | . as $p
  | ($p | map(strings)) as $names | ($names | last) as $field
  | (if $field == "extensionRef" then ["gatewayextensions.gateway.kgateway.dev", "GatewayExtension"]
     elif $field == "authConfigRef" then ["authconfigs.extauth.solo.io", "AuthConfig"]
     elif $field == "rateLimitConfigRefs" then ["ratelimitconfigs.ratelimit.solo.io", "RateLimitConfig"]
     elif $field == "wafPolicyRef" then ["wafpolicies.waf.solo.io", "WAFPolicy"]
     elif $field == "backendRef" or $field == "jwksBackendRef" or $field == "wafServerRef" then []
     else null end) as $to
  | select($to) | ($s | getpath($p)) | select(.name)
  | (if $to == [] then ref($ns; ""; "Service")
     else (.namespace // $ns) as $n | {rtype:$to[0], kind:$to[1], ns:$n, name, id:rid($to[0]; $n; .name)} end)
    + {via:(first($names[] | select(IN("accessLog","tracing","tunnel"))) // $names[0])};

# Names of the Secrets a spec points at. Names only: nothing here reads a Secret.
def secret_names:
  [ (.spec // {}) | paths as $p | select(($p | map(strings) | last // "") | test("([sS]ecretRef|[cC]ertificateRefs)$"))
    | getpath($p) | objects | select((.kind // "Secret") == "Secret") | .name // empty ] | unique;
def secrets_row: secret_names | if length > 0 then {secrets:.} else {} end;

# What a policy sets, by field name. A feature that is switched off says so.
def features:
  def named: .key + (if (.value | type) == "object" and (.value | has("disable")) then " (disabled)" else "" end);
  [ .spec // {} | to_entries[] | select(.key | test("^target(Refs|Selectors)$") | not)
    # ListenerPolicy nests what it sets under default and perPort.
    | if .key == "default" then (.value | to_entries[] | if .key == "httpSettings" then (.value | to_entries[] | named) else named end)
      elif .key == "perPort" then "settings for port " + ([.value[]?.port | tostring] | join(", "))
      else named end ];

# Solo's extauth, rate limit and WAF CRs report .status.state; the others use conditions.
def state_status:
  if honor|not then "na"
  elif (.status.state? | type) == "string" then
    (.status.state | ascii_downcase | if . == "accepted" then "ok" elif . == "rejected" or . == "invalid" then "bad" else "na" end)
  elif (.status.ancestors? // []) != [] then policy_status
  else cond_status(null) end;
def state_lines:
  if honor and ((.status.state? | type) == "string") then ["state=" + .status.state + (if .status.message then " — " + .status.message else "" end)]
  else cond_lines([.status.conditions[]?, .status.ancestors[]?.conditions[]?]) end;

# ── Panel text ──
def match_text:
  ( if (.path | type) == "object" then .path.value + ({Exact:" (exact)", RegularExpression:" (regex)"}[.path.type // ""] // "")
    elif (.method | type) == "object" then (.method.service // "*") + "/" + (.method.method // "*")
    else "" end )
  + (if (.method | type) == "string" then " " + .method else "" end)
  + ([.headers[]?.name] | if length > 0 then " header " + join(", ") else "" end)
  + ([.queryParams[]?.name] | if length > 0 then " query " + join(", ") else "" end);
def backend_text($many):
  ( if (.group // "") == "delegation.kgateway.dev" then "routes labeled " + .name + " in " + (if .namespace == "all" then "any namespace" else .namespace // "this namespace" end)
    else (.kind // "Service") + " " + (if .namespace then .namespace + "/" else "" end) + .name + (if .port then ":" + (.port|tostring) else "" end) end )
  + (if $many then " (weight " + ((.weight // 1)|tostring) + ")" else "" end);
def rule_text:
  ((.backendRefs // []) | length > 1) as $many
  | (if .name then "[" + .name + "] " else "" end)
  + ([.matches[]? | match_text | select(. != "")] | if length == 0 then "all" else join(" or ") end) + " → "
  + ([ (.backendRefs[]? | backend_text($many)),
       (.filters[]? | if .type == "ExtensionRef" then .extensionRef.kind + " " + .extensionRef.name
                      elif .type == "RequestRedirect" then "redirect" else empty end) ]
     | if length == 0 then "no backend" else join(", ") end);
def rule_path: first(.matches[]? | match_text | select(. != "")) // "";
def section_word: {Gateway:"listener", ListenerSet:"listener", Service:"port", Backend:"port"}[.] // "rule";
def cpu_text: [.spec.template.spec.containers[0].resources | (.requests.cpu // empty | "request " + tostring), (.limits.cpu // empty | "limit " + tostring)]
  | if length == 0 then "none set" else join(", ") end;

$snap[0] as $snap | $own[0] as $own
| (reduce $snap[] as $o ({}; .[$o._rtype] += [$o])) as $by
| def all($t): $by[$t] // [] | .[];
  def mine_gw: $own.gateways[key] == me;

  [all("gateways.gateway.networking.k8s.io") | select(mine_gw)] as $gws
| ($gws | map({key:key, value:.}) | from_entries) as $gwAt
| [$snap[] | select(($own.routes[rkey] // []) | index(me))] as $rts
| ($rts | map({key:rkey, value:.}) | from_entries) as $rtAt

# ownership.jq doesn't export ListenerSet owners: they follow the parent Gateway, and one whose
# Gateway is missing goes to the same product that ownerless routes go to.
| [all("listenersets.gateway.networking.k8s.io")
    | select(($own.gateways[(.spec.parentRef.namespace // .metadata.namespace) + "/" + (.spec.parentRef.name // "")] // $own.fallback) == me)] as $lsets
| ($lsets | map({key:key, value:((.spec.parentRef.namespace // .metadata.namespace) + "/" + (.spec.parentRef.name // ""))}) | from_entries) as $lsetGw

# ── Classes and the control plane ──
| [all("gatewayclasses.gateway.networking.k8s.io") | select($own.classes[.metadata.name] == me)] as $allClasses
| ($gws | map({key:(.spec.gatewayClassName // ""), value:true}) | from_entries) as $usedClass
| [$allClasses[] | select($usedClass[.metadata.name])] as $classes
# The controller Deployment is named for the last part of its controllerName. A proxy Deployment
# carries its Gateway's name in the same label, so rule those out.
| def controls($seg): lbl("gateway.networking.k8s.io/gateway-name") == null and lbl("gateway.solo.io/gatewayclass") == null
    and (lbl("app.kubernetes.io/name") == $seg or .metadata.name == $seg);
  def segment: .spec.controllerName | split("/") | last;
  [$allClasses[] | segment] as $allSegs
| [all("deployments.apps") | select(. as $d | any(($allSegs + ["enterprise-kgateway", "kgateway"] | unique)[]; . as $s | $d | controls($s)))] as $allCtl
| [$allCtl[] | select(. as $d | any($classes[]; segment as $s | $d | controls($s)))] as $ctl
| [all("deployments.apps") | select((lbl("gateway.solo.io/gatewayclass")) as $c | $c != null and $own.classes[$c] == me)] as $allExt
| [$allExt[] | select($usedClass[lbl("gateway.solo.io/gatewayclass")])] as $ext
| ($ext | map({key:(lbl("gateway.solo.io/gatewayclass") + " " + (lbl("gateway.solo.io/extension") // "")), value:oid}) | from_entries) as $extAt
| def proxy_gw: .metadata.namespace + "/" + (lbl("gateway.networking.k8s.io/gateway-name") // "");
  ([all("deployments.apps") | select($gwAt[proxy_gw])] | map({key:proxy_gw, value:.}) | from_entries) as $proxyAt
| [all("pods") | select($gwAt[proxy_gw])] as $pods

# ── Delegation ──
| [$own.delegations[] | select($rtAt[.parent] and $rtAt[.child])] as $dels
# "<parent> <via>" → the paths that hand over to it, for the edge label.
| (reduce ($rts[] | rkey as $k | .spec.rules[]? | rule_path as $p | .backendRefs[]? | select(is_delegation) | [$k + " " + .name, $p]) as $x
    ({}; .[$x[0]] += [$x[1]])) as $delPaths
| (reduce $dels[] as $d ({}; .[$d.child][$d.parent] = true)) as $parentsOf
| (reduce $dels[] as $d ({}; .[$d.parent][$d.via][$d.child] = true)) as $childrenVia

# Gateways each route ends up on, followed down through delegation until nothing changes.
| ([$rts[] | . as $r | {key:rkey, value:([ $r.spec.parentRefs[]? | ((.namespace // $r.metadata.namespace) + "/" + .name) as $k
          | if (.kind // "Gateway") == "Gateway" then $k elif .kind == "ListenerSet" then $lsetGw[$k] else empty end
          | select(. and $gwAt[.]) ] | unique)}] | from_entries) as $direct
| def spread: . as $now | (reduce $dels[] as $d (.; .[$d.child] = ((.[$d.child] + .[$d.parent]) | unique))) | if . == $now then . else spread end;
  ($direct | spread) as $gwsOf

# ── Policies and what they attach to ──
| (["enterprisekgatewaytrafficpolicies.enterprisekgateway.solo.io", "trafficpolicies.gateway.kgateway.dev",
    "listenerpolicies.gateway.kgateway.dev", "httplistenerpolicies.gateway.kgateway.dev",
    "backendconfigpolicies.gateway.kgateway.dev"]) as $polTypes
| [$polTypes[] | all(.)] as $ownPols

# Routes' backends, used to tell whose a BackendTLSPolicy or ReferenceGrant is. true = ours.
| def route_backends: .metadata.namespace as $ns
    | (.spec.rules[]? | (.backendRefs[]?, (.filters[]?.requestMirror.backendRef // empty), (.backendRefs[]?.filters[]?.requestMirror.backendRef // empty)))
    | select(is_delegation | not) | ref($ns; ""; "Service");
  (reduce ($snap[] | select($own.routes[rkey]) | (($rtAt[rkey] != null) | tostring) as $m | route_backends | select(.id) | [.id, $m]) as $x
    ({}; .[$x[0]][$x[1]] = true)) as $backendUse
| [all("backendtlspolicies.gateway.networking.k8s.io") | .metadata.namespace as $ns
    | [.spec.targetRefs[]? | ref($ns; ""; "Service") | $backendUse[.id // ""] | select(.)] as $u
    | . + {_ours:(any($u[]; .["true"]) or ($u | length) == 0)}] as $allTls
| [$allTls[] | select(._ours) | del(._ours)] as $tls
| ($ownPols + $tls) as $pols

# One attachment per policy and target. A policy can name several rules of one route, so the
# sections are collected here, and null means the whole object.
| ([$snap[] | select(.metadata.labels) | {k:(._rtype + " " + (.metadata.namespace // "")), o:{id:oid, name:.metadata.name, labels:.metadata.labels}}]
    | group_by(.k) | map({key:.[0].k, value:map(.o)}) | from_entries) as $labeled
| def attachments: . as $p | .metadata.namespace as $ns
    | [ (.spec.targetRefs[]? | . as $t | ref($ns; ""; "Service") | . + {section:($t.sectionName // null), rel:"targetRef"}),
        (.spec.targetSelectors[]? | . as $t | ref_rtype($t.group; $t.kind) as $rt
          | ($labeled[($rt // "") + " " + $ns] // [])[] | select(.labels | matches_labels($t.matchLabels))
          | {id, name, kind:$t.kind, rtype:$rt, ns:$ns, section:($t.sectionName // null), rel:"targetSelector"}) ];
  ($pols | map({key:oid, value:attachments}) | from_entries) as $attach

# Policies a route names in an ExtensionRef filter, and DirectResponses.
| def ext_refs: .metadata.namespace as $ns
    | .spec.rules[]? | (.filters[]?, .backendRefs[]?.filters[]?) | select(.type == "ExtensionRef") | .extensionRef | ref($ns; ""; "");
  (reduce ($rts[] | $gwsOf[rkey] as $g | ext_refs | select(.id) | [.id, $g]) as $x ({}; .[$x[0]] += $x[1])) as $extRefGws
# GatewayClasses whose Gateways a policy ends up on. They decide which extension Deployments serve it.
| ($rts | map({key:oid, value:$gwsOf[rkey]}) | from_entries) as $gwsById
| ($gws | map({key:oid, value:[key]}) | from_entries) as $gwSelf
| ($lsets | map({key:oid, value:[$lsetGw[key]]}) | from_entries) as $lsetSelf
| def classes_of: oid as $id | [ $attach[$id][]?.id // empty | ($gwsById[.] // $gwSelf[.] // $lsetSelf[.] // [])[] ] + ($extRefGws[$id] // [])
    | map($gwAt[.] | select(.) | .spec.gatewayClassName) | unique;
  # Shared services a policy needs from its class. One that brings its own server doesn't.
  def needs: .spec as $s | [
      (if $s.entExtAuth and ($s.entExtAuth | (has("disable") or has("extensionRef")) | not) then ["entExtAuth", "solo-ext-auth"] else empty end),
      (if $s.entRateLimit.global and ($s.entRateLimit.global.extensionRef | not) then ["entRateLimit", "solo-rate-limiter"] else empty end),
      (if $s.entWAF and ($s.entWAF | (has("disable") or has("wafServerRef")) | not) then ["entWAF", "solo-waf"] else empty end)];
  ([$ownPols[] | . as $p | needs as $n | select($n != []) | classes_of[] as $c | $n[]
    | {source:($p|oid), via:.[0], class:$c, extension:.[1], target:$extAt[$c + " " + .[1]]}]) as $served
| ($served | map(select(.target) | {key:.target, value:true}) | from_entries) as $extUsed

# ── ReferenceGrants ──
# Our cross-namespace refs, each once, by the namespace they point into.
| def crossing($g; $k): .metadata.namespace as $ns | . as $o
    | (if $k == "Gateway" then (.spec.listeners[]?.tls.certificateRefs[]? | {kind:(.kind // "Secret"), group:(.group // ""), ns:(.namespace // $ns), name, id:($o|oid)})
       elif ($k | test("Route$")) then route_backends else (spec_refs | select(.group != null)) end)
    | select(.ns != $ns) | {fg:$g, fk:$k, fn:$ns, to:{kind, group, ns, name, id}};
  ([($gws[], $rts[], $ownPols[], all("gatewayextensions.gateway.kgateway.dev"), all("backends.gateway.kgateway.dev"))
     | crossing(.apiVersion | split("/")[0]; .kind)] | unique | group_by(.to.ns) | map({key:.[0].to.ns, value:.}) | from_entries) as $cross
# Whose routes and Gateways live in a namespace: "<kind> <ns>" → {true|false}
| (reduce ($snap[] | if $own.routes[rkey] then [.kind + " " + .metadata.namespace, ($rtAt[rkey] != null)]
                     elif ._rtype == "gateways.gateway.networking.k8s.io" then ["Gateway " + .metadata.namespace, mine_gw] else empty end) as $x
    ({}; .[$x[0]][$x[1]|tostring] = true)) as $nsUse
| [all("referencegrants.gateway.networking.k8s.io") | . as $g
    | [($cross[.metadata.namespace] // [])[] | . as $c
        | select(any($g.spec.from[]?; .group == $c.fg and .kind == $c.fk and .namespace == $c.fn)
             and any($g.spec.to[]?; (.group // "") == $c.to.group and .kind == $c.to.kind and (.name == null or .name == $c.to.name)))] as $used
    | . + {_used:$used, _ours:(($used | length) > 0
        # Unused by us: leave it out only when it clearly serves another product.
        or (any(.spec.from[]?; if .group == gwapi then ($nsUse[.kind + " " + .namespace] // {}) | (.["false"] and (.["true"]|not)) else (.group | test("kgateway") | not) end) | not))}] as $allGrants
| [$allGrants[] | select(._ours)] as $grants

# ── Everything else that is drawn ──
| [("gatewayextensions.gateway.kgateway.dev", "directresponses.gateway.kgateway.dev", "authconfigs.extauth.solo.io", "ratelimitconfigs.ratelimit.solo.io",
    "wafpolicies.waf.solo.io", "enterprisekgatewaydestinationselectors.enterprisekgateway.solo.io", "backends.gateway.kgateway.dev") | all(.)] as $extras
| [("enterprisekgatewayparameters.enterprisekgateway.solo.io", "gatewayparameters.gateway.kgateway.dev") | all(.)] as $params
| def params_ref: .spec.parametersRef // .spec.infrastructure.parametersRef | select(.) | select(.name);
  (reduce ($allClasses[] | . as $c | params_ref | ref("default"; "gateway.kgateway.dev"; "GatewayParameters") | select(.id)
      | [.id, $c.metadata.name + (if $usedClass[$c.metadata.name] then "" else " (no Gateway uses it)" end)]) as $x ({}; .[$x[0]] += [$x[1]])) as $paramClasses

| [$gws[], $rts[], $lsets[], $classes[], $ctl[], $ext[], $pods[], $pols[], ($grants[] | del(._used, ._ours)), $extras[], $params[]] as $drawn
| ($drawn | map({key:oid, value:.}) | from_entries) as $objs

# A parent route and its child often share a name. Add the namespace when a label is ambiguous.
| (reduce $drawn[] as $o ({}; .[$o.kind + " " + $o.metadata.name] += 1)) as $names
| def draw($extra): (if .metadata.namespace and $names[.kind + " " + .metadata.name] > 1 then {label:(.metadata.name + "\n(" + .metadata.namespace + ")")} else {} end) as $l
    | node($l + $extra);

  { edition: (if any($allClasses[]; .spec.controllerName | test("^solo\\.io/")) or any($gws[]; .spec.gatewayClassName | test("enterprise"))
                or any($snap[]; ._rtype | endswith("enterprisekgateway.solo.io")) then "enterprise" else "community" end),
    version: ([$ctl[] | lbl("app.kubernetes.io/version") // image_tag] | unique | map(select(. != "")) | if length > 0 then join(" and ")
      else first($proxyAt[] | lbl("app.kubernetes.io/version") // empty) // "" end),
    objs: $objs,
    skipped: [
      ($allClasses[] | select($usedClass[.metadata.name] | not) | "GatewayClass (no Gateway uses it)"),
      ($allCtl[] | select($objs[oid] | not) | "Deployment (controller, no Gateway uses it)"),
      ($allExt[] | select($objs[oid] | not) | "Deployment (extension of an unused GatewayClass)"),
      ($proxyAt[] | "Deployment (gateway proxy, shown on its Gateway)"),
      ($allTls[] | select(._ours | not) | "BackendTLSPolicy (for another product's routes)"),
      ($allGrants[] | select(._ours | not) | "ReferenceGrant (for another product's routes)"),
      # The pods and Services an install or a Gateway creates. The Deployment or Gateway stands for them.
      (all("pods"), all("services") | . as $o
        | if $gwAt[proxy_gw] then (if .kind == "Service" then "Service (gateway proxy)" else empty end)
          elif ($own.classes[lbl("gateway.solo.io/gatewayclass") // ""] == me) or any($allSegs | unique | .[]; . as $s | $o | controls($s))
          then .kind + " (control plane)" else empty end) ],
    elements: (
      # ── Gateway, class, controller, extensions, pods ──
      [$gws[] | $proxyAt[key] as $px | draw({role:"dataplane", plane:"data", root:true, status:cond_status("Programmed"),
        detail:({class:(.spec.gatewayClassName // "-"), address:(if honor then ([.status.addresses[]?.value] | if length == 0 then "-" else join(", ") end) else "-" end),
          listeners:[.spec.listeners[]? | .name + ": " + .protocol + "/" + (.port|tostring) + " (" + (.hostname // "*") + "), routes from " + (.allowedRoutes.namespaces.from // "Same")]}
          + (if $px then {proxy:("ready " + ($px|ready_text) + ", image " + ($px|image_tag))} else {} end)
          + secrets_row + {conditions:cond_lines([.status.conditions[]?])})})]
      + [$classes[] | draw({role:"class", status:cond_status("Accepted"), detail:{controllerName:.spec.controllerName, conditions:cond_lines([.status.conditions[]?])}})]
      + [$ctl[] | draw({role:"controlplane", plane:"control", status:deploy_status, detail:{ready:ready_text, image:image_tag, cpu:cpu_text}})]
      + [$ext[] | draw({role:"controlplane", plane:"control", aux:($extUsed[oid] | not), status:deploy_status,
          detail:{extension:(lbl("gateway.solo.io/extension") // "-"), class:lbl("gateway.solo.io/gatewayclass"), ready:ready_text, image:image_tag, cpu:cpu_text}})]
      + [$pods[] | draw({role:"dataplane", plane:"data", status:pod_status, detail:{phase:(.status.phase // "-"), node:(.spec.nodeName // "-")}})]
      # A file render usually has no GatewayClass, because an install creates it. That isn't a missing ref.
      + [$gws[] | . as $g | (.spec.gatewayClassName // "") as $c | select($fileMode != "true" or any($classes[]; .metadata.name == $c))
          | edge($g|oid; rid("gatewayclasses.gateway.networking.k8s.io"; ""; $c); "gatewayClassName"; "GatewayClass")]
      + [$classes[] | . as $c | segment as $s | $ctl[] | select(controls($s)) | oid as $d
          | edge($c|oid; $d; "controllerName"; "Deployment"), ($gws[] | select(.spec.gatewayClassName == $c.metadata.name) | edge($d; oid; "manages"; "Gateway"))]
      + [$ext[] | edge(rid("gatewayclasses.gateway.networking.k8s.io"; ""; lbl("gateway.solo.io/gatewayclass")); oid; "extension"; "Deployment")]
      + [$pods[] | edge(rid("gateways.gateway.networking.k8s.io"; .metadata.namespace; lbl("gateway.networking.k8s.io/gateway-name")); oid; "pod"; "Pod")]

      # ── Parameters, from the class (shared services, proxy defaults) or the Gateway ──
      + [$params[] | draw({role:"parameters", config:true,
          detail:({sets:([.spec.kube // {} | to_entries[] | if .key == "sharedExtensions" then (.value | to_entries[] | "sharedExtensions." + .key + (if .value.enabled == false then " (disabled)" else "" end)) else .key end]
                     | if length == 0 then [.spec // {} | keys[]?] else . end)}
            + (if $paramClasses[oid] then {"used by class":$paramClasses[oid]} else {} end) + secrets_row)})]
      + [($classes[], $gws[]) | . as $o | params_ref | ref($o.metadata.namespace // "default"; "gateway.kgateway.dev"; "GatewayParameters")
          | select(.id) | edge($o|oid; .id; "parametersRef"; .kind)]

      # ── ListenerSets ──
      + [$lsets[] | draw({role:"listener", config:true, status:cond_status("Accepted"),
          detail:({listeners:[.spec.listeners[]? | .name + ": " + (.protocol // "?") + "/" + ((.port // 0)|tostring) + " (" + (.hostname // "*") + ")"]}
            + secrets_row + {conditions:cond_lines([.status.conditions[]?])})})]
      + [$lsets[] | . as $l | .spec.parentRef | select(.name) | ref($l.metadata.namespace; gwapi; "Gateway") | select(.id) | up_edge($l|oid; .id; "parentRef"; .kind)]

      # ── Routes ──
      + [$rts[] | . as $r | rkey as $k | (($parentsOf[$k] // {}) | length) as $np
          | ($np + ([.spec.parentRefs[]? | select((.kind // "Gateway") != "HTTPRoute")] | length)) as $total
          | draw({role:"route", config:true, status:route_status("kgateway$"),
            detail:({hostnames:([.spec.hostnames[]?] | if length > 0 then . elif $np > 0 then ["(from the parent route)"] else ["*"] end), rules:[.spec.rules[]? | rule_text]}
              + ([.metadata.labels // {} | .["delegation.kgateway.dev/label"] // empty] | if . == [] then {} else {"delegation label":.[0]} end)
              + ([.spec.parentRefs[]? | select(.kind == "HTTPRoute") | (.namespace // $r.metadata.namespace) + "/" + .name] | if . == [] then {} else {"names as parent":.} end)
              + ([.spec.rules[]?.backendRefs[]? | select(is_delegation) | . as $b | backend_text(false) + ": " + (($childrenVia[$k][$b.name] // {}) | length | tostring) + " found"] | unique
                  | if . == [] then {} else {"delegates to":.} end)
              + (if $np > 0 then {"parent routes":($np|tostring)} else {} end)
              + (if $total > 32 then {note:("⚠ " + ($total|tostring) + " parents. Route status holds 32: traffic still works, but the status stops updating.")} else {} end)
              + {conditions:cond_lines([.status.parents[]?.conditions[]?])})})]
      + [$rts[] | . as $r | .spec.parentRefs[]? | ref($r.metadata.namespace; gwapi; "Gateway")
          | select(.id and .kind != "HTTPRoute") | select(.kind != "Gateway" or ($own.gateways[.ns + "/" + .name] // me) == me)
          | up_edge($r|oid; .id; "parentRef"; .kind)]
      # A child's own parentRefs to HTTPRoutes limit which parents it accepts. Say so on an edge from any other parent.
      + ($dels | group_by([.parent, .child]) | map(.[0] as $d | $rtAt[$d.child] as $c
          | ([.[] | $delPaths[.parent + " " + .via][]?] | map(select(. != "")) | unique) as $paths
          | [$c.spec.parentRefs[]? | select(.kind == "HTTPRoute") | "httproutes.gateway.networking.k8s.io " + (.namespace // $c.metadata.namespace) + "/" + .name] as $named
          | edge($d.parent|own_id; $d.child|own_id; "delegates"; "HTTPRoute")
          | .data.relation = "delegates" | .data.refCount = ([1, ($paths|length)] | max)
          | .data.rel = "delegates" + (if ($paths|length) == 0 then "" else " " + $paths[0] + (if ($paths|length) > 1 then " +" + (($paths|length) - 1 | tostring) else "" end) end)
              + (if ($named|length) > 0 and ($named | index($d.parent) | not) then " (child names other)" else "" end)))
      # A child named directly that doesn't exist. (A label that matches nothing is a line in the panel.)
      + ([$rts[] | . as $r | .spec.rules[]?.backendRefs[]? | select(.kind == "HTTPRoute" and .name != "*") | ref($r.metadata.namespace; gwapi; "HTTPRoute")
          | select(.id) | select($rtAt[.rtype + " " + .ns + "/" + .name] | not) | edge($r|oid; .id; "delegates"; "HTTPRoute")] | count_edges)
      + ([$rts[] | . as $r | .spec.rules[]?.backendRefs[]? | select(is_delegation | not) | ref($r.metadata.namespace; ""; "Service")
          | select(.id) | edge($r|oid; .id; "backendRef"; .kind)] | count_edges)
      + ([$rts[] | . as $r | .spec.rules[]? | (.filters[]?, .backendRefs[]?.filters[]?) | .requestMirror.backendRef // empty | ref($r.metadata.namespace; ""; "Service")
          | select(.id) | edge($r|oid; .id; "mirror"; .kind)] | count_edges)
      + ([$rts[] | . as $r | ext_refs | select(.id) | edge($r|oid; .id; "extensionRef"; .kind)] | count_edges)

      # ── Policies ──
      + [$pols[] | . as $p | oid as $id | $attach[$id] as $at | classes_of as $cls | draw({role:"policy", config:true, status:policy_status,
          detail:({targets:([$at[] | .kind + " " + .name + (if .section then ", only " + (.kind|section_word) + " " + .section else "" end) + (if .rel == "targetSelector" then " (by label)" else "" end)]
                     | if length > 0 then . elif $extRefGws[$id] then ["(named by a route's ExtensionRef filter)"] else ["(none)"] end)}
            + ([.spec.targetSelectors[]? | .kind + " with " + ([.matchLabels // {} | to_entries[] | .key + "=" + .value] | join(", "))] | if . == [] then {} else {selectors:.} end)
            + {sets:features}
            + ([$served[] | select(.source == $id) | .extension + (if .target then "" else ": no Deployment for class " + .class end)] | unique | if . == [] then {} else {"served by":.} end)
            + secrets_row + {conditions:cond_lines([.status.ancestors[]?.conditions[]?])})})]
      + [$pols[] | oid as $id | $attach[$id] | map(select(.id)) | group_by(.id)[] | .[0] as $t | length as $n
          | ([.[].section | values] | unique) as $s
          | up_edge($id; $t.id; $t.rel; $t.kind) | .data.relation = $t.rel | .data.refCount = $n
          | if ($s|length) > 0 then .data.rel += ": " + (if ($s|length) == $n then "" else "all, " end) + ($t.kind|section_word) + " " + ($s|join(", ")) else . end]
      + ([($ownPols[], $extras[]) | . as $o | spec_refs | select(.id) | edge($o|oid; .id; .via; .kind)] | count_edges)
      + ([$served[] | select(.target) | edge(.source; .target; .via; "Deployment")] | unique)

      # ── What policies and routes name ──
      + [$extras[] | . as $o | draw({role:(if .kind == "Backend" then "backend" else "extension" end), config:true, status:state_status,
          detail:((if .kind == "Backend" then {type:(.spec.type // ([.spec // {} | keys[]] | join(", "))), hosts:[.spec.static.hosts[]? | .host + ":" + (.port|tostring)]}
             elif .kind == "GatewayExtension" then {type:(.spec.type // ([.spec // {} | keys[]] | join(", ")))}
             elif .kind == "DirectResponse" then {returns:((.spec.status // "-")|tostring)}
             elif .kind == "AuthConfig" then {checks:[.spec.configs[]? | keys[] | select(. != "name")]}
             elif .kind == "RateLimitConfig" then {limits:[.spec | .. | objects | select(.requestsPerUnit?) | (.requestsPerUnit|tostring) + " per " + ((.unit // "?")|tostring|ascii_downcase)]}
             elif .kind == "EnterpriseKgatewayDestinationSelector" then {header:(.spec.header.name // "-")}
             else {sets:features} end) + secrets_row + {conditions:state_lines})})]
      + ([$extras[] | select(.kind == "Backend") | . as $o | .spec.priorityGroups[]?.backendRefs[]? | ref($o.metadata.namespace; "gateway.kgateway.dev"; "Backend")
          | select(.id) | edge($o|oid; .id; "priorityGroup"; .kind)] | count_edges)

      # ── ReferenceGrants, tied to each cross-namespace target they open. A grant for a Gateway's
      # certificates points at the Gateway, because Secrets are never drawn. ──
      + [$grants[] | ._used as $u | del(._used, ._ours) | draw({role:"grant", config:true,
          detail:{from:[.spec.from[]? | .kind + " in " + .namespace], to:[.spec.to[]? | .kind + " " + (.name // "(any)")],
            "used by":([$u[] | .fk + " in " + .fn + " → " + .to.kind + " " + .to.name] | unique | if . == [] then ["nothing"] else . end)}})]
      + [$grants[] | . as $g | [._used[].to | select(.id) | {id, kind}] | unique[] | up_edge($g|oid; .id; "permits"; .kind)]
    ) }
