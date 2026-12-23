# gloo-edge.jq — classic Gloo Edge (the gateway.solo.io / gloo.solo.io API) for `solomog graph`.
#
#   gloo → Gateway → VirtualService → RouteTable (→ RouteTable …) → Upstream | UpstreamGroup → Service
#
# A Gloo Edge Gateway doesn't list its routes, and a delegating route often doesn't name its
# RouteTables: both select them. So most of this file repeats the selection that the gloo
# controller does, including its defaults. The rules come from projects/gateway/pkg/translator
# in github.com/solo-io/gloo.
#
# Gateway API objects that a gloo install can also serve ("Gloo Gateway") aren't drawn here.

include "common";

def R: { gw:"gateways.gateway.solo.io", hgw:"httpgateways.gateway.solo.io", tgw:"tcpgateways.gateway.solo.io",
  vs:"virtualservices.gateway.solo.io", rt:"routetables.gateway.solo.io", up:"upstreams.gloo.solo.io", ug:"upstreamgroups.gloo.solo.io",
  vho:"virtualhostoptions.gateway.solo.io", ro:"routeoptions.gateway.solo.io", lo:"listeneroptions.gateway.solo.io", hlo:"httplisteneroptions.gateway.solo.io",
  auth:"authconfigs.enterprise.gloo.solo.io", rlc:"ratelimitconfigs.ratelimit.solo.io", set:"settings.gloo.solo.io", proxy:"proxies.gloo.solo.io" };
def key: .metadata.namespace + "/" + .metadata.name;
def index_by(f): map({key:f, value:.}) | from_entries;
def oneline: gsub("\\s+"; " ") | ltrimstr(" ") | rtrimstr(" ");
# Long lists (a VirtualService can have hundreds of routes) are cut in the panel; the YAML has them all.
def cap($n): if length > $n then .[0:$n] + ["… and \(length - $n) more (see the YAML)"] else . end;
def none($text): if length == 0 then $text else . end;

# ── Status ──
# .status.statuses is keyed by the namespace of the gloo that wrote it. Older releases, and
# RateLimitConfig, have a single .status.state, which can be the enum number or upper case.
def state_name: if . == null then "Pending" elif type == "number" then ["Pending","Accepted","Rejected","Warning"][.] // "Unknown"
  else (.[0:1] | ascii_upcase) + (.[1:] | ascii_downcase) end;
def reports: [(.status.statuses // {} | to_entries[] | .value + {by:.key}),
    (.status // {} | select(.state != null) | . + {by:(.reportedBy // "")})]
  | map({by, state:(.state | state_name), why:((.reason // .message // "") | oneline), sub:(.subresourceStatuses // {})});
def edge_status: if honor|not then "na" else [reports[].state]
  | if any(. == "Rejected") then "bad" elif any(. == "Warning") then "warn" elif length > 0 and all(. == "Accepted") then "ok" else "na" end end;
def status_lines: if honor|not then ["(status not evaluated)"] else
  [reports[] | (.state + (if .by == "" then "" else " (" + .by + ")" end) + (if .why == "" then "" else ": " + .why end)),
    # What the generated Proxy reports about this object. Its own state can still be Accepted.
    (.sub | to_entries[] | (.value.state | state_name) as $s | select($s != "Accepted")
      | (.key | ltrimstr("*v1.")) + "=" + $s + ": " + ((.value.reason // "") | oneline))]
  | none(["(none reported)"]) end;

# ── Selectors ──
# Kubernetes label requirements. The operator can be the enum name or its number. An invalid
# expression matches nothing: gloo reports it and selects no object.
def op_name: if type == "number" then ["Equals","DoubleEquals","NotEquals","In","NotIn","Exists","DoesNotExist","GreaterThan","LessThan"][.] else . // "Equals" end;
def meets($labels): (.operator | op_name) as $op | (.values // []) as $v | $labels[.key] as $have
  | if $op == "Equals" or $op == "DoubleEquals" then ($v|length) == 1 and $have == $v[0]
    elif $op == "In" then $have != null and ($v | index([$have])) != null
    elif $op == "NotEquals" then ($v|length) == 1 and $have != $v[0]
    elif $op == "NotIn" then ($v|length) > 0 and ($have == null or ($v | index([$have])) == null)
    elif $op == "Exists" then $have != null
    elif $op == "DoesNotExist" then $have == null
    elif $op == "GreaterThan" or $op == "LessThan" then
      ([$have, $v[0]] | map(try tonumber catch null)) as [$a, $b]
      | $a != null and $b != null and (if $op == "GreaterThan" then $a > $b else $a < $b end)
    else false end;
def has_labels($want): (.metadata.labels // {}) as $l | ($want // {}) | to_entries | all($l[.key] == .value);
def meets_all($exprs): (.metadata.labels // {}) as $l | all($exprs[]?; meets($l));
# An empty list means every namespace. Only a RouteTable selector differs (see selected_tables).
def in_ns($list): .metadata.namespace as $ns | (($list // [])|length) == 0 or any($list[]; . == "*" or . == $ns);
def expr_text: .key + " " + (.operator | op_name) + (if ((.values // [])|length) > 0 then " " + (.values | join(",")) else "" end);
def sel_text: [((.labels // {}) | to_entries[] | .key + "=" + .value), ((.expressions // [])[] | expr_text)] | join(", ") | none("(any label)");

# ── References ──
# to(resource; kind; $ns): a {name, namespace} ref → {id, kind, text}. Gloo Edge doesn't default a missing
# namespace except for an Upstream in a routeAction, so a ref without one finds nothing: it becomes a ghost.
def to($rtype; $kind; $ns): select(type == "object" and (.name // "") != "")
  | ((.namespace // "") | if . == "" then ($ns // "(no namespace)") else . end) as $n
  | {id:rid($rtype; $n; .name), kind:$kind, text:($kind + " " + $n + "/" + .name)};
def dest($ns): (.upstream | to(R.up; "Upstream"; $ns)),
  (.kube | select(.) | . as $k | .ref | to("services"; "Service"; null) | .text += ":" + ($k.port // "?" | tostring));
def dest_text($ns): [dest($ns) | .text] | first // (if .consul then "Consul service " + (.consul.serviceName // "?") else "(no destination)" end);
# Every reference inside an options block, at any depth. rel is the edge label.
def option_refs: [.. | objects
  | (.extauth | objects | .configRef | to(R.auth; "AuthConfig"; null) | .rel = "extauth"),
    (to_entries[] | select(.key | test("^rateLimit(Early|Regular)?Configs$")) | .key as $k | .value | objects | .refs[]?
      | to(R.rlc; "RateLimitConfig"; null) | .rel = $k),
    (.shadowing | objects | .upstream | to(R.up; "Upstream"; null) | .rel = "shadowing"),
    (.upstreamRef | to(R.up; "Upstream"; null) | .rel = "jwks"),
    (.collectorUpstreamRef | to(R.up; "Upstream"; null) | .rel = "tracing"),
    (.extProcServerRef | to(R.up; "Upstream"; null) | .rel = "extProc"),
    (.extauthzServerRef | to(R.up; "Upstream"; null) | .rel = "extauth server"),
    (.ratelimitServerRef | to(R.up; "Upstream"; null) | .rel = "rate limit server"),
    (.cachingServiceRef | to(R.up; "Upstream"; null) | .rel = "cache server")];
def delegated_options($rtype; $kind): [.optionsConfigRefs.delegateOptions[]? | to($rtype; $kind; null) | .rel = "delegateOptions"];
# What an options block does, by name: the refs it holds, extauth switched off, then the other keys.
def options_text: (. // {}) as $o | [($o | option_refs[] | .rel + " " + .text),
    (if $o.extauth.disable then "extauth disabled" else empty end), (if $o.extauth.customAuth then "extauth customAuth" else empty end),
    ($o | keys_unsorted[] | select(test("^(extauth|rateLimit(Early|Regular)?Configs|shadowing)$") | not))];
def secret_names: [.. | objects | to_entries[] | select((.key | test("[sS]ecretRef$|^sharedSecretRef$|KeyRef$|^keyRef$")) and (.value|type) == "object" and .value.name)
    | (.value.namespace // "") + "/" + .value.name] | unique;
def tls_text: if .sslConfig then [ "yes" + (.sslConfig.sniDomains // [] | if length > 0 then ", SNI " + join(", ") else "" end),
    (.sslConfig | secret_names[] | "secret " + .) ] else "no" end;

def matcher_text: [ (if .exact then "= " + .exact elif .regex then "~ " + .regex elif .prefix then .prefix elif .connectMatcher then "CONNECT" else "/" end),
    (.methods // [] | if length > 0 then join(",") else empty end),
    (.headers[]? | (if .invertMatch then "no " else "" end) + "header " + .name + (if (.value // "") != "" then "=" + .value else "" end)),
    (.queryParameters[]? | "query " + .name + (if (.value // "") != "" then "=" + .value else "" end)) ] | join(" ");

# ── Upstream target ──
def upstream_type: . as $s | first(("kube","static","aws","awsEc2","consul","azure","gcp","ai","pipe") | select($s[.])) // "unknown";
def upstream_host: if .kube then ["Service " + (.kube.serviceNamespace // "?") + "/" + (.kube.serviceName // "?") + ":" + (.kube.servicePort // "?" | tostring)]
    + (if .kube.selector then ["subset " + (.kube.selector | to_entries | map(.key + "=" + .value) | join(","))] else [] end)
  elif .static then [.static.hosts[]? | (.addr // "?") + ":" + (.port // "?" | tostring)]
  elif .aws then ["region " + (.aws.region // "?")] + [.aws.lambdaFunctions[]? | "Lambda " + (.lambdaFunctionName // .logicalName // "?")]
  elif .awsEc2 then ["EC2 " + (.awsEc2.region // "?")]
  elif .consul then ["Consul service " + (.consul.serviceName // "?")]
  elif .azure then ["Azure function app " + (.azure.functionAppName // "?")]
  elif .gcp then [.gcp.host // "?"]
  elif .ai then [.ai | keys_unsorted | join(", ")]
  elif .pipe then ["unix socket " + (.pipe.path // "?") + " in the proxy pod"]
  else [] end;

def auth_steps: [.spec.configs[]? | . as $c | (keys_unsorted | map(select(. != "name")) | first // "?") as $t
  | (if $c.name then $c.name + ": " else "" end) + $t + (if $t == "oauth2" then " " + ($c.oauth2 | keys_unsorted | first // "") else "" end)
    + ([$c.opaAuth.modules[]? | (.namespace // "") + "/" + .name] | if length > 0 then ", modules in ConfigMap " + join(", ") else "" end)
    + (($c.passThroughAuth.grpc.address // $c.passThroughAuth.http.url // $c.opaServerAuth.serverAddr) | if . then ", " + . else "" end)];

# "quay.io/solo-io/gloo:1.20.0@sha256:…" → "1.20.0". The registry can have a port.
def image_version: ((.image // "") | split("@")[0] // "" | split("/")[-1] // "" | split(":")) | if length > 1 then last else "" end;
def container_text: .name + " " + image_version;
# Native sidecars are init containers that keep running.
def containers: [.containers[]?, (.initContainers[]? | select(.restartPolicy == "Always"))];

# ── The model ──
$snap[0] as $snap
| ($snap | group_by(._rtype) | map({key:.[0]._rtype, value:.}) | from_entries) as $by
| def all_of($t): $by[R[$t]] // [];
  def ours: (.metadata.labels.gloo // "") != "" and ((.metadata.labels["gateway.networking.k8s.io/gateway-name"] // "") == "");
  ($snap | map({key:oid, value:true}) | from_entries) as $exists
| all_of("gw") as $gws | all_of("vs") as $vss | all_of("rt") as $rts | all_of("set") as $settings
| [($by["deployments.apps"], $by["daemonsets.apps"]) // [] | .[] | select(ours)] as $deps
| [$deps[] | select(.metadata.labels.gloo == "gloo")] as $gloos
| [($by["pods"] // [])[] | select(ours)] as $pods
| ($by["services"] // []) as $svcs

# ── Installs: a gloo and its Settings, which live in one namespace ──
# By default a gloo reads Gateways only from its own namespace, and everything else from every
# namespace. watchNamespaceSelectors needs the namespaces' labels, which aren't in the snapshot,
# so with a selector every namespace counts as watched.
| ([$gloos[] | {key:.metadata.namespace, value:oid}] | from_entries) as $glooid
| ([$settings[] | select(.metadata.name == "default")] | index_by(.metadata.namespace)) as $setby
| ([($glooid, $setby) | keys[]] | unique | map(. as $ns | $setby[$ns].spec as $s
    | {ns:$ns, gloo:$glooid[$ns], everyGateway:($s.gateway.readGatewaysFromAllNamespaces // false),
       watch:($s.watchNamespaces // [] | if length == 0 or index([""]) or index(["*"]) then null else . + [$ns] end)})) as $installs
| def watched($ins): .metadata.namespace as $ns | ($ins|length) == 0 or any($ins[]; .watch == null or (.watch | index([$ns])) != null);
  def readers: .metadata.namespace as $ns | [$installs[] | select(.ns == $ns or .everyGateway)];
  # Panel rows that most kinds share.
  def common_rows: (if watched($installs) then {} else {"not read":"settings.watchNamespaces doesn't include this namespace"} end) + {status:status_lines};

# ── Which VirtualServices an httpGateway takes ──
# TLS always filters first: a listener with TLS takes only VirtualServices with an sslConfig, one
# without takes the others, even when the Gateway names them.
  def pick($ssl; $ins): (. // {}) as $h | $h.virtualServiceNamespaces as $nss
    | [$vss[] | select(((.spec.sslConfig != null) == $ssl) and watched($ins))] as $can
    | if $h.virtualServiceExpressions then
        {rel:"virtualServiceExpressions", how:("by expression " + ($h.virtualServiceExpressions | sel_text)),
         ids:[$can[] | select(in_ns($nss) and meets_all($h.virtualServiceExpressions.expressions)) | oid]}
      elif (($h.virtualServiceSelector // {})|length) > 0 then
        {rel:"virtualServiceSelector", how:("by label " + ({labels:$h.virtualServiceSelector} | sel_text)),
         ids:[$can[] | select(in_ns($nss) and has_labels($h.virtualServiceSelector)) | oid]}
      elif (($h.virtualServices // [])|length) > 0 then
        ($can | map({key:oid, value:true}) | from_entries) as $ok
        | [$h.virtualServices[] | to(R.vs; "VirtualService"; null)] as $refs
        | {rel:"virtualServices", how:"by name", ids:[$refs[] | .id | select($ok[.] or ($exists[.]|not))],
           refused:[$refs[] | select($exists[.id] and ($ok[.id]|not)) | .text], lost:[$refs[] | select($exists[.id]|not) | .text]}
      else {rel:"takes all", how:"no selector: every one", ids:[$can[] | select(in_ns($nss)) | oid]} end
    | .ssl = $ssl
    | .text = ([.how + (if ($nss // [])|length > 0 then " in " + ($nss|join(", ")) else "" end)
        + (if $ssl then ", with sslConfig" else ", without sslConfig" end) + " → " + ((.ids|length) - (.lost // []|length) | tostring) + " VirtualService(s)"]
        + [.refused[]? | "not taken, " + . + " has " + (if $ssl then "no sslConfig" else "an sslConfig" end) + " or isn't watched"]
        + [.lost[]? | "missing: " + .]);
  def pick_edges($from): . as $p | .ids[] | edge($from; .; $p.rel; "VirtualService");

# ── TCP hosts, on a Gateway or a MatchableTcpGateway ──
  def tcp_hosts: [.tcpHosts[]? | .name as $n | .destination // {}
    | {text:(($n // "(unnamed)") + " → " + (if .single then (.single | dest_text(null)) elif .multi then [.multi.destinations[]? | (.destination | dest_text(null)) + " weight " + (.weight // 0 | tostring)] | join(", ")
        elif .upstreamGroup then ([.upstreamGroup | to(R.ug; "UpstreamGroup"; null) | .text] | first // "?") elif .forwardSniClusterName then "the SNI name" else "?" end)),
       refs:[(.single // empty | dest(null)), (.multi.destinations[]?.destination | dest(null)), (.upstreamGroup | to(R.ug; "UpstreamGroup"; null))]}];

# ── Which RouteTables a delegateAction selects ──
# Without namespaces, a selector looks only in the namespace of the object that delegates.
# Tenants on one cluster can bring hundreds of selectors and tables, so labels go through an
# index and each distinct selector is resolved once.
  [$rts[] | select(watched($installs)) | {id:oid, ns:.metadata.namespace, metadata:{labels:.metadata.labels, namespace:.metadata.namespace}}] as $tables
| (reduce $tables[] as $t ({}; reduce (($t.metadata.labels // {}) | to_entries[]) as $l (.; .[$l.key + "=" + $l.value] += [$t]))) as $bylabel
| def selected_tables($ns): . as $s | (if (($s.namespaces // [])|length) == 0 then [$ns] else $s.namespaces end) as $nss
    | if (($s.labels // {})|length) > 0 then
        if (($s.expressions // [])|length) > 0 then []
        else ($s.labels | to_entries[0]) as $l | [$bylabel[$l.key + "=" + $l.value][]? | select(has_labels($s.labels) and in_ns($nss)) | .id] end
      else [$tables[] | select(in_ns($nss) and meets_all($s.expressions)) | .id] end;
  def routes: if .kind == "RouteTable" then .spec.routes else .spec.virtualHost.routes end // [];
  # The deprecated inline name + namespace wins over ref, and ref over selector.
  def named_table: if ((.name // "") + (.namespace // "")) != "" then {name, namespace} else .ref end;
  def sel_key($ns): ((.namespaces // [])|length) as $n | {labels, expressions, namespaces, ns:(if $n == 0 then $ns else null end)} | tojson;
  (reduce ($vss[], $rts[]) as $o ({}; reduce ($o | routes[] | .delegateAction | select(.) | select((named_table | not) and .selector) | .selector) as $s
     (.; ($s | sel_key($o.metadata.namespace)) as $k | if .[$k] then . else .[$k] = ($s | selected_tables($o.metadata.namespace)) end))) as $selected

# ── Routes: panel lines and references of every VirtualService and RouteTable ──
| def route($ns): . as $r | (.routeAction // {}) as $a
    | (if .delegateAction then .delegateAction as $d | ($d | named_table) as $ref
         | if $ref then [$ref | to(R.rt; "RouteTable"; null) | .rel = "delegates"] | {refs:., to:([.[].text] | first // "RouteTable with no name")}
           elif $d.selector then ($selected[$d.selector | sel_key($ns)] // []) as $ids
             | {refs:[$ids[] | {id:., kind:"RouteTable", rel:"delegates by selector"}],
                to:("RouteTables with " + ($d.selector | sel_text) + " in " + ($d.selector.namespaces // [] | if length == 0 then $ns else join(", ") end)
                  + (if ($d.selector.labels // {} | length) > 0 and ($d.selector.expressions // [] | length) > 0 then ": invalid, labels and expressions can't be combined"
                     elif ($ids|length) == 0 then ": matches nothing" else " (\($ids|length))" end))}
           else {refs:[], to:"nothing: the delegateAction has no ref or selector"} end
       elif $a.single then {refs:[$a.single | dest($ns)], to:($a.single | dest_text($ns))}
       elif $a.multi then {refs:[$a.multi.destinations[]?.destination | dest($ns)],
         to:([$a.multi.destinations[]? | (.destination | dest_text($ns)) + " weight " + (.weight // 0 | tostring)] | join(", "))}
       elif $a.upstreamGroup then [$a.upstreamGroup | to(R.ug; "UpstreamGroup"; null)] | {refs:., to:([.[].text] | first // "?")}
       elif $a.clusterHeader then {refs:[], to:("the cluster named in header " + $a.clusterHeader)}
       elif $a.dynamicForwardProxy then {refs:[], to:"the requested host (dynamic forward proxy)"}
       elif .redirectAction then {refs:[], to:("redirect " + ([.redirectAction | .hostRedirect, .pathRedirect, .prefixRewrite, (if .httpsRedirect then "to https" else null end) | values] | join(" ")))}
       elif .directResponseAction then {refs:[], to:("direct response " + (.directResponseAction.status // "?" | tostring))}
       else {refs:[], to:"(no action)"} end) as $t
    | (delegated_options(R.ro; "RouteOption")) as $opts
    | ([.options, $a.multi.destinations[]?.options | select(.)]) as $blocks
    | { line:(([$r.matchers[]? | matcher_text] | none(["/"]) | join(" or ")) + " → " + $t.to
          + ([($blocks[] | options_text[]), ($opts[] | .text)] | if length > 0 then " [" + join("; ") + "]" else "" end)),
        refs:([$t.refs[] | .rel //= "routeAction"] + $opts + [$blocks[] | option_refs[]]) };
  ([$vss[], $rts[] | {key:oid, value:(.metadata.namespace as $ns | [routes[] | route($ns)])}] | from_entries) as $routes

# ── Gateways ──
| ([$gws[] | readers as $ins | (.spec.ssl // false) as $ssl | (.spec.hybridGateway // null) as $hy
    | { key:oid, value:{
        read:(($installs|length) == 0 or ($ins|length) > 0), ins:$ins,
        proxies:(.spec.proxyNames // [] | none(["gateway-proxy"])),
        type:(if $hy then "hybrid" elif .spec.tcpGateway then "TCP" else "HTTP" end),
        # matchedGateways is inline and wins over the delegated Matchable*Gateways.
        picks:(if $hy then [$hy.matchedGateways[]? | select(.httpGateway) | (.matcher.sslConfig != null) as $mssl | .httpGateway | pick($mssl; $ins)]
               elif .spec.tcpGateway then [] else [.spec.httpGateway | pick($ssl; $ins)] end),
        tcp:([.spec.tcpGateway, $hy.matchedGateways[]?.tcpGateway | select(.) | tcp_hosts[]]),
        children:(if $hy and ($hy.matchedGateways | not) then
            [ ("delegatedHttpGateways", "delegatedTcpGateways") as $f | $hy[$f] | select(.) | . as $d
              | (if $f == "delegatedHttpGateways" then ["hgw", "MatchableHttpGateway"] else ["tgw", "MatchableTcpGateway"] end) as [$t, $kind]
              | if $d.ref then ($d.ref | to(R[$t]; $kind; null)) as $x
                  # A TLS mismatch between the Gateway's selector and the child rules the child out.
                  | (first(all_of($t)[] | select(oid == $x.id)) // null) as $o
                  | select($o == null or $f == "delegatedTcpGateways" or (($d.sslConfig != null) == ($o.spec.matcher.sslConfig != null))) | $x + {rel:$f}
                else ($d.selector // {}) as $s | all_of($t)[]
                  | select(($f == "delegatedTcpGateways" or (($d.sslConfig != null) == (.spec.matcher.sslConfig != null)))
                      and in_ns($s.namespaces) and has_labels($s.labels) and meets_all($s.expressions) and watched($ins))
                  | {id:oid, kind:$kind, rel:$f} end ] else [] end) }}] | from_entries) as $gw
| ([all_of("hgw")[] | {key:oid, value:((.spec.matcher.sslConfig != null) as $s | .spec.httpGateway | pick($s; $installs))}] | from_entries) as $hgw

# ── Proxies: the Deployment or DaemonSet that serves a Gateway's proxyNames ──
# The chart labels it gateway-proxy-id.
| [$deps[] | select(.metadata.labels.gloo == "gateway-proxy" or .metadata.labels["gateway-proxy-id"])] as $proxies
| def proxy_name: .metadata.labels["gateway-proxy-id"] // .metadata.name;
  ([$gws[] | oid as $id | select($gw[$id].read) | .metadata.namespace as $ns | $gw[$id].proxies[] as $p
    | ([$proxies[] | select(proxy_name == $p)] | (map(select(.metadata.namespace == $ns)) | none(null)) // .) as $d
    | if ($d|length) > 0 then $d[] | edge($id; oid; "proxy"; .kind)
      else [$pods[] | select(.metadata.labels["gateway-proxy-id"] == $p)] as $loose
        | if ($loose|length) > 0 then $loose[] | edge($id; oid; "pod"; "Pod")
          # Files rarely hold the proxy, so its absence means something only on a cluster.
          elif $fileMode == "true" then empty else edge($id; rid("deployments.apps"; $ns; $p); "proxy"; "Deployment") end end]
   + [$proxies[] | . as $d | $pods[] | select(.metadata.namespace == $d.metadata.namespace and (.metadata.labels | matches_labels($d.spec.selector.matchLabels)))
      | edge($d|oid; oid; "pod"; "Pod")]) as $proxyedges
| ([$proxyedges[].data | select(.refKind == "Pod") | {key:.target, value:true}] | from_entries) as $proxypods

# ── Edges ──
# A Gateway that no gloo reads takes nothing and configures no proxy, so it has no edges.
| ( [ $gws[] | oid as $id | $gw[$id] as $g | select($g.read)
      | ($g.ins[] | .gloo | select(.) | up_edge(.; $id; "manages"; "Gateway")),
        ($g.picks[] | pick_edges($id)), ($g.children[] | edge($id; .id; .rel; .kind)),
        ($g.tcp[].refs[] | edge($id; .id; "tcpHost"; .kind)),
        ([.spec.options, .spec.httpGateway.options, .spec.hybridGateway | select(.) | option_refs[]][] | edge($id; .id; .rel; .kind)) ]
  + [ $installs[] | select(.gloo and $setby[.ns]) | edge(.gloo; $setby[.ns]|oid; "config"; "Settings") ]
  + [ $settings[] | oid as $id | .spec // {} | option_refs[] | edge($id; .id; .rel; .kind) ]
  + [ all_of("hgw")[] | oid as $id | ($hgw[$id] | pick_edges($id)), (.spec.httpGateway.options // {} | option_refs[] | edge($id; .id; .rel; .kind)) ]
  + [ all_of("tgw")[] | oid as $id | .spec.tcpGateway // {} | tcp_hosts[].refs[] | edge($id; .id; "tcpHost"; .kind) ]
  + [ $vss[], $rts[] | oid as $id | $routes[$id][].refs[] | edge($id; .id; .rel; .kind) ]
  + [ $vss[] | oid as $id | .spec.virtualHost // {} | (delegated_options(R.vho; "VirtualHostOption")[], (.options // {} | option_refs[])) | edge($id; .id; .rel; .kind) ]
  + [ all_of("vho")[], all_of("ro")[], all_of("lo")[], all_of("hlo")[] | oid as $id | .spec.options // {} | option_refs[] | edge($id; .id; .rel; .kind) ]
  + [ all_of("ug")[] | oid as $id | .spec.destinations[]? | .destination // {} | dest(null) | edge($id; .id; "destination"; .kind) ]
  + [ all_of("up")[] | oid as $id | .spec.kube | select(. and .serviceName)
      | edge($id; rid("services"; .serviceNamespace // "(no namespace)"; .serviceName); "kube"; "Service") ]
  | count_edges) as $refs
# A Service that leads back to one of gloo's own servers (rate limiter, extauth) → its Deployment.
| ([$refs[].data | select(.refKind == "Service") | {key:.target, value:true}] | from_entries) as $svcrefs
| [ $svcs[] | select($svcrefs[oid]) | . as $s | $deps[]
    | select(.metadata.namespace == $s.metadata.namespace and (.spec.template.metadata.labels | matches_labels($s.spec.selector)))
    | edge($s|oid; oid; "selects"; "Deployment") ] as $server
# The rate limiter keeps its counters in the Redis its REDIS_URL names, when that runs here.
| [ $deps[] | . as $d | .metadata.namespace as $ns | .spec.template.spec.containers[]?.env[]? | select(.name == "REDIS_URL") | .value // "" | split(":")[0] | split(".")[0] as $host
    | $svcs[] | select(.metadata.namespace == $ns and .metadata.name == $host) | . as $s
    | $deps[] | select(.metadata.namespace == $ns and (.spec.template.metadata.labels | matches_labels($s.spec.selector)))
    | edge($d|oid; oid; "REDIS_URL"; "Deployment") ] as $redis
| ($refs + $proxyedges + $server + $redis) as $edges

# ── Roots and what they reach, by the page's rules ──
# The Gateways that a gloo reads. In files without a gloo, nothing leads to the Settings.
| ([$gws[] | oid | select($gw[.].read)]) as $rootgws
| ($rootgws + (if ($rootgws|length) > 0 then [$settings[] | select($glooid[.metadata.namespace]|not) | oid] else [] end)) as $roots
| (reduce $edges[].data as $e ({}; if $e.up then .[$e.target] += [$e.source] else .[$e.source] += [$e.target] end)) as $next
| ({hit:($roots | map({key:., value:true}) | from_entries), todo:$roots}
   | until((.todo|length) == 0; .hit as $h | ([.todo[] | $next[.][]?] | unique | map(select($h[.]|not))) as $new
       | {hit:($h + ($new | map({key:., value:true}) | from_entries)), todo:$new}) | .hit) as $used
# Discovery makes an Upstream for every Service on the cluster. The page hides the unused ones but would
# leave their Services behind as loose nodes, so those edges are dropped. The panel still names the Service.
| [$edges[] | select(.data.refKind != "Service" or ($roots|length) == 0 or $used[.data.source])] as $edges
| ([$edges[].data | (.source, .target) | {key:., value:true}] | from_entries) as $linked

# ── Nodes ──
| def edge_node($extra): node({status:edge_status, config:true} + $extra);
  def policy_node($detail): edge_node({role:"policy", detail:({options:(.spec.options | options_text),
      # Only Gloo Gateway (Gateway API mode) reads targetRefs; classic Gloo Edge needs a delegateOptions ref.
      targetRefs:(if .spec.targetRefs then [.spec.targetRefs[] | (.kind // "?") + " " + (.name // "?") + " (Gateway API, not drawn)"] else null end)} + $detail + common_rows)});
  ( [ $gws[] | oid as $id | $gw[$id] as $g | node({kindKey:"gloo-edge/Gateway", role:"dataplane", plane:"data", root:$g.read, config:($g.read|not), status:edge_status,
        detail:((if $g.read then {} else {"not read":"it isn't in gloo's namespace, and settings.gateway.readGatewaysFromAllNamespaces is off"} end) + {
          type:$g.type, port:(.spec.bindPort // "?" | tostring), TLS:(if $g.type == "hybrid" then null elif .spec.ssl then "yes" else "no" end), proxies:$g.proxies,
          virtualServices:(if $g.read and ($g.picks|length) > 0 then [$g.picks[].text[]] else null end),
          matchables:(if $g.type == "hybrid" and ($g.picks|length) + ($g.tcp|length) == 0 then "delegates to \($g.children|length) Matchable gateway(s)" else null end),
          tcpHosts:(if ($g.tcp|length) > 0 then [$g.tcp[].text] else null end),
          options:([.spec.options, .spec.httpGateway.options | select(.) | options_text[]] | none(null)), status:status_lines })}) ]
  + [ all_of("hgw")[] | oid as $id | edge_node({role:"dataplane", plane:"data", detail:({TLS:(if .spec.matcher.sslConfig then "yes" else "no" end),
        sources:([.spec.matcher.sourcePrefixRanges[]? | "\(.addressPrefix)/\(.prefixLen)"] | none(null)), virtualServices:$hgw[$id].text} + common_rows)}) ]
  + [ all_of("tgw")[] | edge_node({role:"dataplane", plane:"data", detail:({TLS:(if .spec.matcher.sslConfig then "yes" else "no" end), tcpHosts:[.spec.tcpGateway // {} | tcp_hosts[].text]} + common_rows)}) ]
  + [ $vss[] | oid as $id | edge_node({kindKey:"gloo-edge/VirtualService", role:"route", detail:({
        domains:(.spec.virtualHost.domains // [] | none(["*"])), TLS:(.spec | tls_text),
        "applies to all routes":([(.spec.virtualHost.options | options_text[]), (.spec.virtualHost // {} | delegated_options(R.vho; "VirtualHostOption")[] | .text)] | none(null)),
        routes:([$routes[$id][].line] | cap(40))} + common_rows)}) ]
  + [ $rts[] | oid as $id | edge_node({role:"route", detail:({ labels:[.metadata.labels // {} | to_entries[] | .key + "=" + .value],
        weight:(.spec.weight | if . == null then null else tostring end), routes:([$routes[$id][].line] | cap(40))} + common_rows)}) ]
  + [ all_of("up")[] | edge_node({role:"backend", detail:({ type:(.spec | upstream_type), host:(.spec | upstream_host | cap(20)),
        discovered:(if (.metadata.labels.discovered_by // "") != "" or .spec.discoveryMetadata then "yes, gloo discovery made it" else null end),
        TLS:(if .spec.sslConfig or .spec.static.useTls then "yes" else null end), secrets:(.spec | secret_names | none(null))} + common_rows)}) ]
  + [ all_of("ug")[] | edge_node({role:"backend", detail:({ destinations:[.spec.destinations[]? | (.destination // {} | dest_text(null)) + " weight " + (.weight // 0 | tostring)]} + common_rows)}) ]
  + [ all_of("auth")[] | edge_node({kindKey:"gloo-edge/AuthConfig", role:"policy", detail:({steps:auth_steps, booleanExpr:(.spec.booleanExpr // null), secrets:(.spec | secret_names | none(null))} + common_rows)}) ]
  + [ all_of("rlc")[] | edge_node({role:"policy", detail:({ type:(.spec // {} | keys_unsorted | join(", ")),
        descriptors:([.spec.raw.descriptors[]?, .spec.raw.setDescriptors[]? | [.. | objects | .rateLimit? | select(.) | "\(.requestsPerUnit // 0) per \(.unit // "?")"] as $l
          | (.key // ([.simpleDescriptors[]?.key] | join("+")) | tostring) + (if ($l|length) > 0 then ": " + ($l|join(", ")) else "" end)] | none(null))} + common_rows)}) ]
  + [ all_of("vho")[], all_of("ro")[], all_of("lo")[], all_of("hlo")[] | policy_node({}) ]
  + [ $settings[] | oid as $id | .spec as $s | node({role:"config", config:(($gloos|length) > 0), root:($roots | index([$id]) != null), status:edge_status, detail:{
        watchNamespaces:($s.watchNamespaces // [] | none(if $s.watchNamespaceSelectors then "by namespace label (every namespace is assumed here)" else "all" end)),
        "Gateways read from":(if $s.gateway.readGatewaysFromAllNamespaces then "all watched namespaces" else "gloo's namespace only" end),
        validation:($s.gateway.validation | if . then [(if .alwaysAccept then "alwaysAccept: invalid config is admitted" else "invalid config is refused" end), "allowWarnings: " + (.allowWarnings // false | tostring)] else null end),
        discovery:($s.discovery.fdsMode // null | if . then "function discovery " + tostring else null end),
        servers:([$s // {} | option_refs[] | .rel + " → " + .text] | none(null)), status:status_lines }}) ]
  + [ $deps[] | oid as $id | .metadata.labels.gloo as $what | . as $d | (.spec.template.spec | containers) as $c
      | (any($proxies[]; oid == $id)) as $isproxy
      | node({ role:(if $isproxy then "dataplane" else "controlplane" end), plane:(if $isproxy then "data" else "control" end),
          # A proxy that no Gateway names is unused. The other servers are aux unless something leads to them.
          config:$isproxy, aux:(($isproxy|not) and $what != "gloo" and ($used[$id]|not)), status:deploy_status,
          detail:{ component:$what, ready:(if honor then ready_text else null end), containers:[$c[] | container_text],
            sidecars:(if $isproxy then [$c[] | .name | select(. != "gateway-proxy")] | none(null) else null end),
            services:([$svcs[] | select(.metadata.namespace == $d.metadata.namespace) | . as $s | select($d.spec.template.metadata.labels | matches_labels($s.spec.selector))
              | .metadata.name + " " + (.spec.type // "ClusterIP") + " " + ([.spec.ports[]?.port | tostring] | join(","))] | none(null)) }}) ]
  + [ $pods[] | select($proxypods[oid]) | node({role:"dataplane", plane:"data", config:true, status:pod_status,
        detail:{phase:(if honor then .status.phase else null end), node:(.spec.nodeName // "-"), containers:[.spec | containers[] | container_text]}}) ]
  ) as $nodes

# merge.jq draws missing objects, but by bare kind. VirtualService and AuthConfig exist in other API
# groups too, so their ghosts are made here to get this product's style.
| [ $edges[].data | select((.refKind == "VirtualService" or .refKind == "AuthConfig") and ($exists[.target]|not)) | {id:.target, kind:.refKind} ] | unique as $lost
| (if $fileMode == "true" then "not in this input" else "not in the cluster" end) as $absent
| [ $lost[] | (.id | split(":")[-1] | split("/")) as [$ns, $name] | {data:{id, label:$name, kind, kindKey:("gloo-edge/" + .kind), role:"ghost", plane:null, ns:$ns, name:$name,
      status:"na", ghost:true, missing:true, loaded:"na", rtype:"ghost", origin:$absent, kubectl:("# " + $absent + " — " + .kind + " " + $ns + "/" + $name),
      detail:{note:("Referenced, but " + $absent)}}} ] as $ghosts

# Teams reuse names (every tenant's "backend"), so a name that two objects of a kind share gets its namespace.
| (reduce $nodes[].data as $n ({}; .[$n.kind + " " + $n.name] += 1)) as $names
| ($nodes | map({key:.data.id, value:true}) | from_entries) as $drawn
| ($gloos[0].spec.template.spec.containers // [] | first(.[] | select(.name == "gloo")) // .[0] // {}) as $main
| { edition:(if ($main.image // "") == "" then null elif ($main.image | test("gloo-ee")) then "enterprise" else "community" end),
    version:($main | image_version),
    objs:([$snap[] | {key:oid, value:.} | select($drawn[.key])] | from_entries),
    elements:([$nodes[] | if $names[.data.kind + " " + .data.name] > 1 then .data.label = .data.ns + "/" + .data.name else . end] + $ghosts + $edges),
    # Proxy is what gloo generates from the rest. The other Pods and Services belong to gloo's own Deployments.
    skipped:[all_of("proxy")[].kind, ($pods[] | select($drawn[oid]|not) | .kind), ($svcs[] | select(ours and ($linked[oid]|not)) | .kind)] }
