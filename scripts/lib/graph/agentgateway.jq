# agentgateway.jq — the agentgateway half of `solomog graph`: Cytoscape nodes and edges for the
# Gateways, routes, backends and policies that graph.sh passes in. Kinds beyond those are in agw.jq.
  include "agw";
  $gw[0] as $gws | $gc[0] as $gc | $rt[0] as $rt | $pol[0] as $pol | $be[0] as $be | $pods[0] as $pods | $deps[0] as $deps
  | $grt[0] as $grt | $ls[0] as $ls | $els[0] as $els | $se[0] as $se | $par[0] as $par
  | $idc[0] as $idc | $mod[0] as $mod | $ext[0] as $ext | $side[0] as $side |
  def cond(t): [.status.conditions[]?|select(.type==t).status];
  def stat(t): if honor|not then "na" else (cond(t) as $c | if ($c|length)==0 then "na" elif ($c|all(.=="True")) then "ok" else "bad" end) end;
  def rstat:
    if honor|not then "na" else (
    ([.status.parents[]?.conditions[]?|select(.type=="Accepted").status]) as $a
    | ([.status.parents[]?.conditions[]?|select(.type=="ResolvedRefs").status]) as $r
    | if ($a|length)==0 then "na" elif (($a|all(.=="True")) and ($r|all(.=="True"))) then "ok" else "bad" end) end;
  # Policies use the Gateway-API GEP-713 PolicyStatus shape: conditions live under
  # .status.ancestors[].conditions[] (Accepted + Attached), NOT .status.conditions.
  def pconds: [.status.ancestors[]?.conditions[]?];
  def pstat: if honor|not then "na" else (pconds as $c | if ($c|length)==0 then "na" elif ($c|any(.status!="True")) then "bad" else "ok" end) end;
  def aggregate_refs($relation):
    group_by(.data.source+"|"+.data.target)
    | map(length as $n | .[0]
      | .data.refCount=$n
      | .data.relation=$relation
      | .data.rel=($relation+(if $n>1 then " ×"+($n|tostring) else "" end)));
  # Map a node ns/name into loaded=true|false|na from the dump-derived sets.
  # Capture $id before piping into index — inside index(...), `.` would be $keys.
  def mark_loaded($keys):
    (.ns+"/"+ .name) as $id
    | if ($loaded.hasDump|not) then "na"
      elif (($keys | index($id)) != null) then "true"
      else "false" end;

  # graph.sh passes only the Gateways, routes and classes agentgateway owns (ownership.jq).
  ($gws | map(.metadata.name)) as $gwnames
  | ($gws | map(.metadata.namespace+"/"+.metadata.name)) as $gwkeys
  | ($gwnames[0] // "agw") as $gw0

  # Backends: union of CR backends + route backendRefs + policy backendRefs. Full Kubernetes
  # resource identity keeps same-named enterprise/community CRs as separate graph nodes.
  | ([ ($rt[] | .metadata.namespace as $rns | .spec.rules[]?.backendRefs[]?
         | . as $ref
         | {key:($ref|backend_key($rns; "service")), ns:(.namespace // $rns), name:.name,
            rtype:($ref|backend_rtype("service")), cr:false}),
       ($pol[] | .metadata.namespace as $pns | .. | objects | .backendRef?
         | select(type=="object" and .name? != null) | . as $ref
         | {key:($ref|backend_key($pns; "agentgatewaybackends.agentgateway.dev")),
            ns:(.namespace // $pns), name:.name,
            rtype:($ref|backend_rtype("agentgatewaybackends.agentgateway.dev")), cr:false}),
       ($pol[] | .metadata.namespace as $pns | .spec.targetRefs[]?
         | select((.kind // "")=="Service" or ((.kind // "")|test("Backend"))) | . as $ref
         | {key:($ref|backend_key($pns; "service")), ns:(.namespace // $pns), name:.name,
            rtype:($ref|backend_rtype("service")), cr:false}),
       ($grt[] | .metadata.namespace as $rns | .spec.rules[]?.backendRefs[]?
         | . as $ref
         | {key:($ref|backend_key($rns; "service")), ns:(.namespace // $rns), name:.name,
            rtype:($ref|backend_rtype("service")), cr:false}),
       ($mod[] | .metadata.namespace as $ns
         | (.spec.custom.backendRef, .spec.virtualModel.callout.backendRef)
         | select(type=="object" and .name? != null) | . as $ref
         | {key:($ref|backend_key($ns; "service")), ns:(.namespace // $ns), name:.name,
            rtype:($ref|backend_rtype("service")), cr:false}),
       ($idc[] | .metadata.namespace as $ns
         | .spec.trust.issuers[]? | (.discovery.backendRef, .jwks.remote.backendRef)
         | select(type=="object" and .name? != null) | . as $ref
         | {key:($ref|backend_key($ns; "service")), ns:(.namespace // $ns), name:.name,
            rtype:($ref|backend_rtype("service")), cr:false}),
       ($be[] | {key:(._rtype+":"+.metadata.namespace+"/"+.metadata.name),
                 ns:.metadata.namespace, name:.metadata.name, origin:(._source // null),
                 cr:true, btype:((.spec|keys|map(select(.!="policies"))|first)//"?"), rtype:._rtype,
                 status:stat("Accepted"), conds:(if honor then [.status.conditions[]?|(.type+"="+.status)] else ["(status not evaluated)"] end)}) ]
     | group_by(.key) | map((map(select(.cr)) | first) // add)) as $backends

  # control-plane deployments (enterprise-agentgateway + its sidecar services)
  | ($deps | map(select(.metadata.name=="enterprise-agentgateway" or (.metadata.name|endswith("-enterprise-agentgateway"))))) as $cp
  # GatewayClass(es) the agentgateway Gateways reference
  | ($gws | map(.spec.gatewayClassName) | unique) as $classes
  # is the core control plane present? (drives the control-plane compound + its edges)
  | ($cp | any(.metadata.name=="enterprise-agentgateway")) as $hasCP

  | {
      cluster:$cluster, edition:$edition, gateways:$gwnames, fileMode:($fileMode=="true"),
      version:$version, versionSource:$versionSource, gitRevision:$gitRevision,
      elements: (
        # ── Gateway nodes (data plane) ──
        [ $gws[] | {data:{
            id:("gateway:"+.metadata.namespace+"/"+.metadata.name), label:.metadata.name,
            kind:"Gateway", role:"dataplane", plane:"data", ns:.metadata.namespace, name:.metadata.name,
            status:stat("Programmed"), rtype:"gateway", loaded:"na",
            origin:(._source // null),
            kubectl:("kubectl get gateway "+.metadata.name+" -n "+.metadata.namespace+" -o yaml"),
            detail:{ class:.spec.gatewayClassName, address:(if honor then (.status.addresses[0].value//"-") else "-" end),
                     listeners:[.spec.listeners[]|(.protocol+"/"+(.port|tostring)+" ("+(.hostname//"*")+")")],
                     conditions:(if honor then [.status.conditions[]?|(.type+"="+.status)] else ["(status not evaluated)"] end) } }} ]

        # ── Control-plane deployment nodes (control plane) ──
        + [ $cp[] | {data:{
            id:("deploy:"+.metadata.namespace+"/"+.metadata.name), label:.metadata.name,
            kind:"Deployment", role:"controlplane", plane:"control", ns:.metadata.namespace, name:.metadata.name,
            aux:(.metadata.name != "enterprise-agentgateway"),
            status:(if honor|not then "na" elif (.status.readyReplicas//0)==(.status.replicas//0) and (.status.replicas//0)>0 then "ok" else "bad" end),
            rtype:"deploy", loaded:"na",
            origin:(._source // null),
            kubectl:("kubectl get deploy "+.metadata.name+" -n "+.metadata.namespace+" -o yaml"),
            detail:{ ready:((.status.readyReplicas//0|tostring)+"/"+(.status.replicas//0|tostring)) } }} ]

        # ── GatewayClass node(s) + the real chain: ──
        #   Gateway --gatewayClassName--> GatewayClass --controllerName--> control plane --manages--> Gateway
        + [ $classes[] as $cn | ($gc[]|select(.metadata.name==$cn)) as $gcx | {data:{
            id:("gatewayclass:"+$cn), label:$cn, kind:"GatewayClass", role:"class", name:$cn, ns:"(cluster-scoped)",
            status:(if honor|not then "na" else ([$gcx.status.conditions[]?|select(.type=="Accepted").status] as $c
                     | if ($c|length)==0 then "na" elif ($c|all(.=="True")) then "ok" else "bad" end) end),
            rtype:"gatewayclass", loaded:"na", origin:(($gcx // {})._source // null),
            kubectl:("kubectl get gatewayclass "+$cn+" -o yaml"),
            detail:{ controllerName:($gcx.spec.controllerName//"-"),
                     conditions:(if honor then [$gcx.status.conditions[]?|(.type+"="+.status)] else ["(status not evaluated)"] end) } }} ]
        + [ $gws[] | {data:{
            id:("e:class:"+.metadata.namespace+":"+.metadata.name), source:("gateway:"+.metadata.namespace+"/"+.metadata.name),
            target:("gatewayclass:"+.spec.gatewayClassName), rel:"gatewayClassName" }} ]
        + (if $hasCP then ($cp[]|select(.metadata.name=="enterprise-agentgateway")) as $d |
            ([ $classes[] as $cn | {data:{ id:("e:ctrl:"+$cn), source:("gatewayclass:"+$cn),
                 target:("deploy:"+$d.metadata.namespace+"/enterprise-agentgateway"), rel:"controllerName" }} ]
             + [ $gws[] as $g | {data:{ id:("e:manages:"+$g.metadata.name),
                 source:("deploy:"+$d.metadata.namespace+"/enterprise-agentgateway"),
                 target:("gateway:"+$g.metadata.namespace+"/"+$g.metadata.name), rel:"manages" }} ])
           else [] end)

        # ── Data-plane pod nodes (labelled with the gateway name) + edge ──
        + [ $pods[] | select(.metadata.labels["gateway.networking.k8s.io/gateway-name"] as $g | $g != null and ($gwnames|index($g))) | {data:{
            id:("pod:"+.metadata.namespace+"/"+.metadata.name), label:.metadata.name,
            kind:"Pod", role:"dataplane", plane:"data", ns:.metadata.namespace, name:.metadata.name,
            status:(if honor|not then "na" elif .status.phase=="Running" then "ok" else "bad" end), rtype:"pod", loaded:"na",
            origin:(._source // null),
            kubectl:("kubectl get pod "+.metadata.name+" -n "+.metadata.namespace+" -o yaml"),
            detail:{ phase:.status.phase, node:(.spec.nodeName//"-") } }} ]
        + [ $pods[] | (.metadata.labels["gateway.networking.k8s.io/gateway-name"]) as $g
            | select($g != null and ($gwnames|index($g)))
            | {data:{ id:("e:pod:"+.metadata.namespace+":"+.metadata.name),
                      source:("gateway:"+.metadata.namespace+"/"+$g), target:("pod:"+.metadata.namespace+"/"+.metadata.name), rel:"pod" }} ]

        # ── HTTPRoute nodes (ALL — including ones not attached to a known Gateway, so
        #    orphans surface) + parentRef edges (drawn only to Gateways that exist) ──
        + [ $rt[] | {data:{
            id:("httproute:"+.metadata.namespace+"/"+.metadata.name), label:.metadata.name,
            kind:"HTTPRoute", role:"route", ns:.metadata.namespace, name:.metadata.name,
            status:rstat, rtype:"httproute",
            loaded:({ns:.metadata.namespace, name:.metadata.name} | mark_loaded($loaded.routes)),
            origin:(._source // null),
            kubectl:("kubectl get httproute "+.metadata.name+" -n "+.metadata.namespace+" -o yaml"),
            detail:{ hostnames:([.spec.hostnames[]?]|if length==0 then ["*"] else . end),
                     paths:([.spec.rules[]?.matches[]?.path.value]|unique|map(select(.!=null))),
                     conditions:(if honor then [.status.parents[]?.conditions[]?|(.type+"="+.status)] else ["(status not evaluated)"] end) } }} ]
        + [ $rt[] | .metadata.namespace as $rns | .metadata.name as $rn
            | .spec.parentRefs[]? | select(((.namespace // $rns)+"/"+.name) as $p | $gwkeys|index($p))
            | {data:{ id:("e:parent:"+$rns+":"+$rn+":"+.name), source:("httproute:"+$rns+"/"+$rn),
                      target:("gateway:"+((.namespace)//$rns)+"/"+.name), rel:"parentRef", refKind:"Gateway" }} ]

        # ── Backend nodes + backendRef edges from routes ──
        + [ $backends[] | {data:{
            # A plain Kubernetes Service named in a backendRef is a Gateway-API backend, but not an
            # agentgateway Backend CR — draw it as its own kind so the two aren't confused.
            id:("backend:"+.key), label:.name, kind:(if (.rtype // "service")=="service" then "Service" else "Backend" end),
            role:(if .cr then "backend" else "external" end), ns:.ns, name:.name,
            status:(.status // "na"), rtype:(.rtype // "service"),
            # Service: found on a loaded route → true; otherwise "na", not false — a Service used
            # only by a policy (e.g. a JWKS fetch) is not recorded on any route.
            loaded:(if (.rtype // "service")=="service"
                    then ({ns:.ns, name:.name} | mark_loaded($loaded.services) | if .=="false" then "na" else . end)
                    else ({ns:.ns, name:.name} | mark_loaded($loaded.backends)) end),
            origin:(.origin // null),
            kubectl:(if .cr then ("kubectl get "+(.rtype)+" "+.name+" -n "+.ns+" -o yaml")
                     elif (.rtype // "service")=="service" then ("kubectl get service "+.name+" -n "+.ns+" -o yaml")
                     else ("kubectl get "+(.rtype)+" "+.name+" -n "+.ns+" -o yaml   # referenced, but no such object") end),
            detail:{ resource:(.rtype // "service"), type:(.btype // "-"),
                     declared:(if .cr then "CR" else "route/policy ref" end),
                     conditions:(.conds // []) } }} ]
        + ([ $rt[] | .metadata.namespace as $rns | .metadata.name as $rn
            | .spec.rules[]?.backendRefs[]? | . as $ref
            | {data:{ id:("e:be:"+$rns+":"+$rn+":"+($ref|backend_key($rns; "service"))),
                      source:("httproute:"+$rns+"/"+$rn),
                      target:("backend:"+($ref|backend_key($rns; "service"))) }} ]
           | aggregate_refs("backendRef"))

        # ── Policy nodes + targetRef edges + backendRef (jwks) edges ──
        + [ $pol[] | {data:{
            id:("policy:"+.metadata.namespace+"/"+.metadata.name), label:.metadata.name,
            kind:.kind, role:"policy", ns:.metadata.namespace, name:.metadata.name,
            status:pstat, rtype:._rtype,
            loaded:({ns:.metadata.namespace, name:.metadata.name} | mark_loaded($loaded.policies)),
            origin:(._source // null),
            kubectl:("kubectl get "+._rtype+" "+.metadata.name+" -n "+.metadata.namespace+" -o yaml"),
            detail:{ targets:[.spec.targetRefs[]?|(.kind+"/"+.name)],
                     conditions:(if honor|not then ["(status not evaluated)"] else
                                 (( [pconds[] | .type+"="+.status+(if .status!="True" then " — "+(.reason//"")+": "+(.message//"") else "" end)] )
                                 | if length==0 then ["(none reported)"] else . end) end) } }} ]
        + [ $pol[] | .metadata.namespace as $pns | .metadata.name as $pn
            | .spec.targetRefs[]? | . as $ref
            | {data:{ id:("e:target:"+$pns+":"+$pn+":"+($ref.kind // "Object")+":"+($ref.namespace // $pns)+":"+$ref.name),
                      source:("policy:"+$pns+"/"+$pn),
                      target:($ref|target_id($pns)),
                      rel:"targetRef", refKind:($ref.kind // "Object") }} ]
        + ([ $pol[] | .metadata.namespace as $pns | .metadata.name as $pn
            | .. | objects | .backendRef? | select(type=="object" and .name? != null) | . as $ref
            | {data:{ id:("e:polbe:"+$pns+":"+$pn+":"+($ref|backend_key($pns; "agentgatewaybackends.agentgateway.dev"))),
                      source:("policy:"+$pns+"/"+$pn),
                      target:("backend:"+($ref|backend_key($pns; "agentgatewaybackends.agentgateway.dev"))) }} ]
           | aggregate_refs("uses"))
        + agw_extra($grt; $ls; $els; $se; $par; $idc; $mod; $ext; $side; $deps; $gc; $pol; $be)
      )
    }
