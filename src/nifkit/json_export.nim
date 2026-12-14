## JSON output for the NIF JSON dialect.
import std/[math, sets]
import ./[codec_limits, document]
import ./private/quoted_strings

export codec_limits

type Frame = object
  node: NifNode
  isObject: bool
  next: int
  keys: HashSet[string]

proc malformed(message: string) {.noreturn.} =
  raiseCodecError(nkeMalformedInput, message)

proc jsonRoot(document: NifDocument): NifNode =
  var roots: seq[NifNode]
  for node in document:
    if node.kind == nfCompound:
      case node.tag
      of ".nif27", ".indexat", ".index", ".vendor", ".platform", ".config": continue
      of ".lang":
        if node.len notin {1, 2} or node[0].kind != nfString or node[0].text != "json":
          malformed("expected the JSON language in the NIF .lang directive")
        if node.len == 2: roots.add node[1]
        continue
      else: discard
    roots.add node
  if roots.len != 1: malformed("a JSON document requires one value")
  roots[0]

proc appendString(output: var string; value: string; limits: CodecLimits) =
  if value.len > limits.maxStringBytes:
    raiseCodecError(nkeStringLimit, "JSON string exceeds configured limit")
  output.appendQuotedString(value, limits)

proc appendValue(output: var string; node: NifNode; limits: CodecLimits;
                 frames: var seq[Frame]) =
  case node.kind
  of nfString: output.appendString(node.text, limits)
  of nfInt: output.boundedAdd($node.intValue, limits)
  of nfUInt: output.boundedAdd($node.uintValue, limits)
  of nfFloat:
    let value = node.floatValue
    if classify(value) in {fcNan, fcInf, fcNegInf}:
      raiseCodecError(nkeNonFiniteFloat, "JSON requires finite numbers")
    output.boundedAdd($value, limits)
  of nfCompound:
    let tag = node.tag
    case tag
    of "true", "false", "null":
      if node.len != 0: malformed("JSON boolean and null nodes must be empty")
      output.boundedAdd(tag, limits)
    of "oconstr", "aconstr":
      if frames.len >= limits.maxNestingDepth:
        raiseCodecError(nkeNestingTooDeep, "JSON exceeds configured nesting depth")
      let isObject = tag == "oconstr"
      if isObject and node.len > limits.maxObjectFields:
        raiseCodecError(nkeTokenLimit, "JSON object exceeds configured field limit")
      if not isObject and node.len > limits.maxContainerItems:
        raiseCodecError(nkeTokenLimit, "JSON array exceeds configured item limit")
      output.boundedAdd(if isObject: '{' else: '[', limits)
      frames.add Frame(node: node, isObject: isObject)
    else: malformed("unknown NIF JSON tag: " & tag)
  else: malformed("unsupported NIF value in JSON")

proc renderJson*(document: NifDocument; limits = defaultCodecLimits()): string =
  ## Renders one JSON value from a tree using the NIF JSON tag vocabulary.
  validLimits(limits)
  var frames: seq[Frame]
  result.appendValue(jsonRoot(document), limits, frames)
  while frames.len != 0:
    let node = frames[^1].node
    let isObject = frames[^1].isObject
    let index = frames[^1].next
    if index == node.len:
      result.boundedAdd(if isObject: '}' else: ']', limits)
      discard frames.pop()
    else:
      if index != 0: result.boundedAdd(',', limits)
      var child = node[index]
      if isObject:
        if child.kind != nfCompound or child.tag != "kv" or child.len != 2 or
            child[0].kind notin {nfString, nfIdentifier}:
          malformed("expected a JSON object field of the form (kv key value)")
        let key = child[0].text
        if frames[^1].keys.containsOrIncl(key): malformed("duplicate JSON object key: " & key)
        result.appendString(key, limits)
        result.boundedAdd(':', limits)
        child = child[1]
      inc frames[^1].next
      result.appendValue(child, limits, frames)

proc nifToJson*(source: string; limits = defaultCodecLimits()): string =
  renderJson(parseNif(source, limits), limits)

proc bifToJson*(source: string; limits = defaultCodecLimits()): string =
  renderJson(parseBifTree(source, limits), limits)
