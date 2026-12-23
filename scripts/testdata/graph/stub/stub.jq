# The smallest useful product model: Gateway → HTTPRoute → Service, and a Widget policy.
include "common";
$snap[0] as $snap | $own[0] as $own
| [$snap[] | select(._rtype == "gateways.gateway.networking.k8s.io" and $own.gateways[.metadata.namespace + "/" + .metadata.name] == "stub")] as $gws
| [$snap[] | select(($own.routes[._rtype + " " + .metadata.namespace + "/" + .metadata.name] // []) | index("stub"))] as $rts
| [$snap[] | select(._rtype == "widgets.stub.example.test")] as $widgets
| { edition: "test", version: "1.0",
    objs: ([$gws[], $rts[], $widgets[]] | map({key:oid, value:.}) | from_entries),
    elements: (
      [$gws[] | node({role:"dataplane", plane:"data", root:true, status:cond_status("Programmed")})]
      + [$rts[] | node({role:"route", config:true, status:route_status("stub")})]
      + [$widgets[] | node({role:"policy", config:true})]
      + [$rts[] | . as $r | .spec.parentRefs[]? | select(($own.gateways[(.namespace // $r.metadata.namespace) + "/" + .name] // "stub") == "stub") | up_edge($r|oid; rid("gateways.gateway.networking.k8s.io"; .namespace // $r.metadata.namespace; .name); "parentRef"; "Gateway")]
      + ([$rts[] | . as $r | .spec.rules[]?.backendRefs[]? | select((.kind // "Service") == "Service") | edge($r|oid; rid("services"; .namespace // $r.metadata.namespace; .name); "backendRef"; "Service")] | count_edges)
      + [$own.delegations[] | select($own.routes[.parent] // [] | index("stub")) | edge(.parent|own_id; .child|own_id; "delegates"; "HTTPRoute")]
      + [$widgets[] | . as $w | .spec.targetRef | select(.) | up_edge($w|oid; rid("httproutes.gateway.networking.k8s.io"; $w.metadata.namespace; .name); "targetRef"; "HTTPRoute")]) }
