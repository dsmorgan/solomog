# manifests.jq — map each drawn node id to its full object, with credentials redacted.
  def redact:
    if type == "object" then
      with_entries(
        if ((.value | type) == "string") and (.key | test("^(accessKey|secretKey|sessionToken|apiKey|api_key|token|password|clientSecret|authorization)$"))
        then .value = "<redacted>"
        elif ((.key == "data") or (.key == "stringData")) and ((.value | type) == "object")
        then .value |= with_entries(.value = (if (.value | type) == "object" or (.value | type) == "array" then .value else "<redacted>" end))
        else .value |= redact end)
    elif type == "array" then map(redact)
    else . end;
  $data[0] as $data | $gws[0] as $gws | $gcs[0] as $gcs | $rts[0] as $rts | $deps[0] as $deps | $pods[0] as $pods | $bes[0] as $bes
  | $pols[0] as $pols | $kobjs[0] as $kobjs | $extras[0] as $extras
  | ($data.elements | map(select(.data.source|not) | .data)) as $nodes
  | reduce $nodes[] as $n ({};
      ($n.rtype) as $k | ($n.ns) as $ns | ($n.name) as $nm | ($n.id) as $id
      | (( if   ($id|startswith("k:")) or $kobjs[$id] then $kobjs[$id]
           elif $k=="gateway"      then first($gws[]|select(.metadata.namespace==$ns and .metadata.name==$nm))
           elif $k=="httproute"    then first($rts[]|select(.metadata.namespace==$ns and .metadata.name==$nm))
           elif $k=="gatewayclass" then first($gcs[]|select(.metadata.name==$nm))
           elif $k=="deploy"       then first($deps[]|select(.metadata.namespace==$ns and .metadata.name==$nm))
           elif $k=="pod"          then first($pods[]|select(.metadata.namespace==$ns and .metadata.name==$nm))
           elif ($k|test("backend")) then first($bes[]|select(._rtype==$k and .metadata.namespace==$ns and .metadata.name==$nm))
           elif ($k|test("polic"))   then first($pols[]|select(.metadata.namespace==$ns and .metadata.name==$nm))
           else null end )
         # first() of no match is empty, and empty resets a reduce. Coalesce to null.
         // (first($extras[] | select(._rtype==$k and ((.metadata.namespace // "(cluster-scoped)")==$ns) and .metadata.name==$nm)) // null)
         ) as $obj
      # Drop kubectl's last-applied-configuration bookkeeping annotation (a redundant
      # serialized copy of the object). It's huge noise and — because it's stored with a
      # trailing newline — YAML-serializes to a blank line + lone "'" that reads like a
      # stray comma. Strip it from BOTH raw and clean (clean stripped it already); drop the
      # annotations map entirely if it was the only key.
      | if $obj != null then .[$id]=($obj
            | del(._rtype, ._source, .metadata._defaultedNamespace)
            | redact
            | del(.metadata.annotations."kubectl.kubernetes.io/last-applied-configuration")
            | if ((.metadata.annotations // {}) | length)==0 then del(.metadata.annotations) else . end)
          else . end)
