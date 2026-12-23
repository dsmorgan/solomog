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
  # Objects by "ns/name" (first one wins), so a large input isn't scanned once per node.
  def at: (.metadata.namespace // "(cluster-scoped)") + "/" + .metadata.name;
  def index_at(f): reduce .[] as $o ({}; ($o | f) as $k | if .[$k] then . else .[$k] = $o end);
  $data[0] as $data | $kobjs[0] as $kobjs
  | ($gws[0] | index_at(at)) as $gws | ($gcs[0] | index_at(at)) as $gcs | ($rts[0] | index_at(at)) as $rts
  | ($deps[0] | index_at(at)) as $deps | ($pods[0] | index_at(at)) as $pods | ($pols[0] | index_at((._rtype // "") + " " + at)) as $pols
  | ($bes[0] | index_at(._rtype + " " + at)) as $bes | ($extras[0] | index_at((._rtype // "") + " " + at)) as $extras
  | ($data.elements | map(select(.data.source|not) | .data)) as $nodes
  | reduce $nodes[] as $n ({};
      ($n.rtype) as $k | ($n.id) as $id | (($n.ns // "") + "/" + ($n.name // "")) as $at
      | (( if   ($id|startswith("k:")) or $kobjs[$id] then $kobjs[$id]
           elif $k=="gateway"      then $gws[$at]
           elif $k=="httproute"    then $rts[$at]
           elif $k=="gatewayclass" then $gcs["(cluster-scoped)/" + ($n.name // "")]
           elif $k=="deploy"       then $deps[$at]
           elif $k=="pod"          then $pods[$at]
           elif (($k // "")|test("backend")) then $bes[$k + " " + $at]
           elif $pols[($k // "") + " " + $at] then $pols[$k + " " + $at]
           else null end )
         // $extras[($k // "") + " " + $at] // null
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
