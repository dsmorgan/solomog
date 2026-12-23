# merge.jq — put the product models on one canvas with the agentgateway / kagent elements.
#
# - One node per id. A node that several models draw keeps the first model's data and lists every
#   product that connects it to something in .products, so it shows in each of those views.
# - One edge per source + target + relation across models.
# - A ref whose target no model drew becomes a Service node when that Service exists, a ghost
#   when the object isn't in the snapshot, and nothing when it exists but isn't drawn.
#
# In: --slurpfile data (page data), models ([{id,elements,objs,version,edition}]), snap, reg; --arg fileMode.

include "common";
$data[0] as $data | $models[0] as $models | $snap[0] as $snap | ($reg[0] | sort_by(.order)) as $reg
| (if $fileMode == "true" then "not in this input" else "not in the cluster" end) as $absent
| ($snap | map({key:oid, value:.}) | from_entries) as $objs
| [ {id:null, elements:$data.elements}, $models[] ]
| map(. as $m | {id:.id,
      nodes:[.elements[] | select(.data.source|not) | if $m.id then .data.product = $m.id else . end],
      edges:[.elements[] | select(.data.source)]}) as $parts

| ([ range(0; $parts|length) as $i | $parts[$i]
     | ([.edges[].data | .source, .target] | map({key:., value:true}) | from_entries) as $linked
     | .nodes[] | {i:$i, linked:($linked[.data.id] // false), n:.} ]) as $all
| (reduce $all[] as $a ({order:[], by:{}};
     (if .by[$a.n.data.id] then . else .order += [$a.n.data.id] end) | .by[$a.n.data.id] += [$a])) as $g
| ([ $g.order[] | $g.by[.] as $copies
     | if ($copies|length) == 1 then $copies[0].n else
         ($copies | map(select(.linked and (.n.data.ghost|not)))) as $use
         | (if ($use|length) > 0 then $use else ($copies | map(select(.n.data.ghost|not)) | if length > 0 then .[0:1] else $copies[0:1] end) end) as $use
         | ($use | map(.n.data.product) | reduce .[] as $p ([]; if index($p) then . else . + [$p] end)) as $products
         | $use[0].n | if ($products|length) > 1 then .data.products = $products else . end
         # Each controller reports on its own half. The node shows the worst, and the panel says whose it is.
         | ($use | map(.n.data | {p:.product, s:.status}) | unique) as $st
         | if ($st | map(.s) | unique | length) > 1 then
             .data.status = first(("bad", "warn", "ok", "na") as $s | select(any($st[]; .s == $s)) | $s)
             | .data.detail["status by product"] = [$st[] | .p + ": " + ({ok:"active", bad:"inactive", warn:"warning"}[.s] // "not reported")] else . end
         # A ReferenceGrant that two products use lists the routes of both.
         | if .data.uses and ($use|length) > 1 then .data.uses = ([$use[].n.data.uses[]?] | unique)
             | .data.detail["used by"] = ([$use[].n.data.detail["used by"][]?] | unique | if length > 1 then map(select(. != "nothing")) else . end) else . end end ]) as $nodes
# A model that only points at a node another model draws shares it too.
| (reduce ($parts[] | select(.id) | .id as $p | .edges[].data | (.source, .target) | [., $p]) as $t ({}; .[$t[0]][$t[1]] = true)) as $touch
| ($nodes | map(if .data.ghost then . else ((.data.products // [.data.product]) as $ps | ($touch[.data.id] // {} | keys) - $ps) as $more
    | if ($more|length) > 0 then .data.products = (.data.products // [.data.product]) + $more else . end end)) as $nodes

| (reduce range(0; $parts|length) as $i ({seen:{}, out:[]};
     [ $parts[$i].edges[] | {k:(.data.source + ">" + .data.target + ">" + (.data.relation // .data.rel)), e:., p:$parts[$i].id} ] as $new
     | .seen as $seen | [$new[] | select($seen[.k]|not)] as $keep
     | .out += [$keep[] | {e, p}] | reduce $keep[] as $x (.; .seen[$x.k] = true))) as $es
| ($nodes | map({key:.data.id, value:true}) | from_entries) as $have

| ([ $es.out[] | select(.p) | .p as $p | .e.data | (.target, .source) as $id | select($have[$id]|not)
     | {id:$id, p:$p, kind:(if $id == .target then .refKind else null end)} ]
   | group_by(.id) | map(. as $refs | .[0].id as $id | $objs[$id] as $o | ([$refs[].p] | unique) as $ps
     | if $o != null then
         if $o.kind == "Service" then $o | node({role:"external", product:$ps[0], detail:{type:(.spec.type // "ClusterIP"), ports:[.spec.ports[]? | (.name // "") + " " + (.port|tostring)]}})
         else empty end
       else ($id | split(":") | last | split("/")) as $t | (first($refs[].kind | values) // "Object") as $kind
         | {data:{ id:$id, label:($t|last), kind:($kind|split("/")|last), kindKey:(if $kind|test("/") then $kind else null end), role:"ghost", product:$ps[0], plane:null,
             ns:(if ($t|length) > 1 then $t[0] else "(cluster-scoped)" end), name:($t|last), status:"na", ghost:true, missing:true, loaded:"na",
             rtype:"ghost", origin:$absent, kubectl:("# " + $absent + " — " + ($kind|split("/")|last) + " " + ($t|join("/"))),
             detail:{note:("Referenced, but " + $absent)} }} end
     | if ($ps|length) > 1 then .data.products = $ps else . end)) as $filled

| $data
| .elements = ($nodes + $filled + [$es.out[].e])
| .products += ($models | map({key:.id, value:true}) | from_entries)
| .sides = [ $reg[] | .id as $p | select(any($models[]; .id == $p)) | {id, label, unusedNote:(.unusedNote // null)} ]
| .objs = (reduce $models[] as $m ({}; . + ($m.objs // {}))
           + ($filled | map(select(.data.ghost|not) | {key:.data.id, value:$objs[.data.id]}) | from_entries))
