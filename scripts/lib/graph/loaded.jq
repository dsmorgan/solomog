# loaded.jq — ns/name sets of what the agentgateway proxies loaded, from every /config_dump ($dumps).
  def route_keys:
    [.[] | .binds[]? | (.listeners // {}) | to_entries[]? | (.value.routes // {}) | to_entries[]?
     | .value | select(.name != null)
     | ((.namespace // "") + "/" + .name)];
  # Plain Service backendRefs never appear in .backends — the dump records them inline on each
  # route as service.name "<ns>/<svc>.<ns>.svc.cluster.local". Collect those as ns/svc.
  def service_keys:
    [.[] | .binds[]? | (.listeners // {}) | to_entries[]? | (.value.routes // {}) | to_entries[]?
     | .value.backends[]? | .service.name? | select(type=="string")
     | split("/") as $p | select(($p|length)==2)
     | ($p[1] | split(".")) as $h | $h[1] + "/" + $h[0]];
  def backend_keys:
    [.[] | .backends[]? | .backend // {} | to_entries[]? | .value
     | select(type=="object" and (.name|type)=="string")
     | ((.namespace // "") + "/" + .name)];
  def policy_keys:
    [.[] | .policies[]? | . as $p
     | (
         (if ($p.name|type)=="object" and ($p.name.name|type)=="string"
          then [($p.name.namespace // "") + "/" + $p.name.name] else [] end)
         + ( ($p.key // "") as $k
             | if ($k|startswith("traffic/")) or ($k|startswith("agw-enterprise-policy/"))
               then ($k|split(":")[0]|split("/")) as $parts
                    | if ($parts|length)>=3 then [$parts[1]+"/"+$parts[2]] else [] end
               elif ($k|test("^[^/]+/[^/]+:"))
               then ($k|split(":")[0]|split("/")) as $parts
                    | if ($parts|length)>=2 then [$parts[0]+"/"+$parts[1]] else [] end
               else [] end)
       )[] ];
  ($dumps | [.[]]) as $all
  | {
      routes:   ($all | route_keys   | unique),
      backends: ($all | backend_keys | unique),
      services: ($all | service_keys | unique),
      policies: ($all | policy_keys  | unique),
      hasDump:  (($dumps|length) > 0)
    }
