# ownership.jq — decide which product each Gateway and route belongs to.
#
# A Gateway belongs to the product whose registry `controller` regex matches its GatewayClass's
# controllerName. When the class isn't in the snapshot (common for file renders), the regex runs
# on the class name. A Gateway whose controller matches nothing is "other" and isn't drawn.
#
# A route belongs to every product that owns one of its parents, followed down through
# delegation (backendRef to a route or a delegation label). A route with a missing parent, or none, goes to the first gateway product present.
#
# In: --slurpfile snap, --slurpfile reg, --arg agwFiles (files hold agentgateway policies or backends). Out:
#   {gateways:{"ns/name":product}, classes:{name:product}, routes:{"<rtype> ns/name":[product]}, present:[product],
#    delegations:[{parent, child, via}]}   parent and child are "<rtype> ns/name"; via is the label or name
# `present` lists the non-built-in products that have something to draw.

$snap[0] as $snap | ($reg[0] | sort_by(.order)) as $reg
| def byrtype($t): $snap[] | select(._rtype == $t);
  def key: (.metadata.namespace // "") + "/" + .metadata.name;
  def owner_of($s): first($reg[] | select(.controller) | .id as $p | .controller as $c | select($s | test($c)) | $p) // "other";
  def is_route: ._rtype | test("^(http|grpc|tcp|tls|udp)routes\\.gateway\\.networking\\.k8s\\.io$");
  def route_rtype: {HTTPRoute:"httproutes",GRPCRoute:"grpcroutes",TCPRoute:"tcproutes",TLSRoute:"tlsroutes",UDPRoute:"udproutes"}[.] + ".gateway.networking.k8s.io";

  ([byrtype("gatewayclasses.gateway.networking.k8s.io")
    | {key:.metadata.name, value:owner_of(.spec.controllerName // "")}] | from_entries) as $classes
| ([byrtype("gateways.gateway.networking.k8s.io")
    | (.spec.gatewayClassName // "") as $c | {key:key, value:($classes[$c] // owner_of($c))}] | from_entries) as $gateways
| ([$snap[] | select(._rtype == "listenersets.gateway.networking.k8s.io" or ._rtype == "enterpriselistenersets.enterprise.solo.io")
    | .metadata.namespace as $ns | {key:key, value:((.spec.parentRef.namespace // $ns) + "/" + (.spec.parentRef.name // ""))}] | from_entries) as $lsets
| [$snap[] | select(is_route)] as $routes

# Owners from parentRefs. "?" is a parent that isn't in the snapshot.
| (reduce $routes[] as $r ({}; .[$r._rtype + " " + ($r|key)] =
    ([ $r.spec.parentRefs[]? | (.namespace // $r.metadata.namespace) as $pns | (.kind // "Gateway") as $k
       | if $k == "Gateway" then ($gateways[$pns + "/" + .name] // "?")
         elif $k | test("ListenerSet$") then ($gateways[$lsets[$pns + "/" + .name] // ""] // "?")
         elif $k == "Service" or $k == "ServiceEntry" then "istio"
         else empty end ] | unique))) as $direct

# Delegation: parent route → child routes, by HTTPRoute backendRef ("*" is every route in the
# namespace) or by delegation label.
| ([ $routes[] as $p | $p.spec.rules[]?.backendRefs[]? | (.name // "") as $via | (.namespace // $p.metadata.namespace) as $ns
     | if (.kind // "") == "HTTPRoute" then .name as $n
         | $routes[] | select(.kind == "HTTPRoute" and .metadata.namespace == $ns and ($n == "*" or .metadata.name == $n))
       elif (.group // "") == "delegation.kgateway.dev" then .name as $n
         | $routes[] | select(.metadata.labels["delegation.kgateway.dev/label"] == $n and ($ns == "all" or .metadata.namespace == $ns))
       else empty end
     | {p:($p._rtype + " " + ($p|key)), c:(._rtype + " " + key), via:$via} ]
   | unique) as $delegations
| (reduce range(0; 10) as $_ ($direct;
    . as $o | reduce $delegations[] as $d ($o; .[$d.c] = ((.[$d.c] // []) + ($o[$d.p] // []) | unique)))) as $owned

| ([$gateways[]] | unique) as $gwowners
| ([$snap[]._rtype] | unique) as $rtypes
| ([$reg[] | select(.id != "core" and (.builtin|not)) | .id as $p
    | select(($gwowners | index($p)) or any(.detect[]?; . as $t | $rtypes | index($t))) | .id]) as $present
| ([$gwowners[] | select(. != "other")]) as $gwp
| (first($reg[] | select(.controller) | .id as $p | select(($gwp | index($p)) or ($present | index($p)) or ($p == "agentgateway" and $agwFiles == "true")) | $p) // "agentgateway") as $fallback
| { gateways:$gateways, classes:$classes, present:$present, fallback:$fallback,
    delegations:[$delegations[] | {parent:.p, child:.c, via}],
    routes:($owned | map_values((if length == 0 then [$fallback] else map(if . == "?" then $fallback else . end) end) | unique)) }
