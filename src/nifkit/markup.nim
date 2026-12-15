## XML and TSX output for NIF markup trees.
import std/[math, sets, strutils]
import ./[codec_limits, document]
import ./private/quoted_strings

export codec_limits

type
  MarkupFormat = enum mfXml, mfTsx
  MarkupWriter = object
    format: MarkupFormat
    limits: CodecLimits
    nimBindings: bool
    tsxModule: bool
    output: string
  ElementFrame = object
    node: NifNode
    name: string
    nextChild: int

proc malformed(message: string) {.noreturn.} =
  raiseCodecError(nkeMalformedInput, message)

proc add(writer: var MarkupWriter; value: string | char) =
  writer.output.boundedAdd(value, writer.limits)

proc checkString(writer: MarkupWriter; value: string) =
  if value.len > writer.limits.maxStringBytes:
    raiseCodecError(nkeStringLimit, "markup string exceeds configured limit")

proc xmlNameStart(code: int): bool =
  case code
  of 0x41..0x5A, 0x5F, 0x61..0x7A, 0xC0..0xD6, 0xD8..0xF6, 0xF8..0x2FF,
      0x370..0x37D, 0x37F..0x1FFF, 0x200C..0x200D, 0x2070..0x218F, 0x2C00..0x2FEF,
      0x3001..0xD7FF, 0xF900..0xFDCF, 0xFDF0..0xFFFD, 0x10000..0xEFFFF: true
  else: false

proc isXmlName(value: string; attribute: bool): bool =
  let start = if attribute and value.startsWith("xml:"): 4 else: 0
  if value.len == start: return false
  for code, first, _ in utf8Chars(value):
    if first < start: continue
    if xmlNameStart(code): continue
    if first == start: return false
    case code
    of 0x2D, 0x2E, 0x30..0x39, 0xB7, 0x300..0x36F, 0x203F..0x2040: discard
    else: return false
  true

const JsNameStart = {'a'..'z', 'A'..'Z', '_', '$'}
const JsNameChar = JsNameStart + {'0'..'9'}

proc isJsName(value: string): bool =
  if value.len == 0 or value[0] notin JsNameStart: return false
  for c in value:
    if c notin JsNameChar: return false
  true

proc isTsxName(value: string; attribute: bool): bool =
  let member = '.' in value
  if member and (attribute or '-' in value): return false
  for part in value.split('.'):
    if part.len == 0 or part[0] notin JsNameStart: return false
    for c in part:
      if c notin JsNameChar + {'-'}: return false
  true

proc checkName(writer: MarkupWriter; name: string; attribute = false) =
  writer.checkString(name)
  case writer.format
  of mfXml:
    if not isXmlName(name, attribute): malformed("invalid XML markup name")
  of mfTsx:
    if not isTsxName(name, attribute): malformed("invalid TSX markup name")

proc appendXml(writer: var MarkupWriter; value: string; attribute: bool) =
  if attribute: writer.add '"'
  for code, first, pastLast in utf8Chars(value):
    case code
    of 0x26: writer.add "&amp;"
    of 0x3C: writer.add "&lt;"
    of 0x3E: writer.add "&gt;"
    of 0x22: writer.add(if attribute: "&quot;" else: "\"")
    of 0x0D: writer.add "&#13;"
    of 0x09: writer.add(if attribute: "&#9;" else: "\t")
    of 0x0A: writer.add(if attribute: "&#10;" else: "\n")
    of 0x00..0x08, 0x0B..0x0C, 0x0E..0x1F, 0xFFFE, 0xFFFF:
      malformed("character is not permitted in XML 1.0")
    else:
      for index in first ..< pastLast: writer.add value[index]
  if attribute: writer.add '"'

proc appendJsString(writer: var MarkupWriter; value: string) =
  writer.output.appendQuotedString(value, writer.limits)

proc isTag(node: NifNode; tag: string): bool =
  node.kind == nfCompound and node.tag == tag

proc importName(writer: MarkupWriter; node: NifNode): string =
  if node.kind != nfIdentifier: malformed("expected a TSX import identifier")
  result = node.text
  writer.checkString(result)
  if not isJsName(result): malformed("invalid TSX import identifier")

proc addImportBinding(bindings: var HashSet[string]; name: string) =
  # Module bindings follow JavaScript's strict-mode identifier rules.
  if name in ["arguments", "await", "break", "case", "catch", "class", "const",
      "continue", "debugger", "default", "delete", "do", "else", "enum", "eval", "export",
      "extends", "false", "finally", "for", "function", "if", "implements", "import",
      "in", "instanceof", "interface", "let", "new", "null", "package", "private",
      "protected", "public", "return", "static", "super", "switch", "this", "throw",
      "true", "try", "typeof", "var", "void", "while", "with", "yield"]:
    malformed("reserved JavaScript name in a TSX import: " & name)
  if bindings.containsOrIncl(name): malformed("duplicate TSX import name: " & name)

proc appendNamedImport(writer: var MarkupWriter; bindings: var HashSet[string];
                       exportName, localName: string) =
  bindings.addImportBinding(localName)
  writer.add exportName
  if exportName != localName:
    writer.add " as "
    writer.add localName

proc appendImport(writer: var MarkupWriter; node: NifNode;
                  bindings: var HashSet[string]) =
  if node.len notin {1, 2} or node[0].kind != nfString or node[0].text.len == 0:
    malformed("expected a module specifier and an optional TSX import binding")
  let specifier = node[0].text
  writer.checkString(specifier)
  writer.add "import "
  if node.len == 2:
    let clause = node[1]
    if clause.kind != nfCompound: malformed("expected a TSX import binding")
    case clause.tag
    of "default", "namespace":
      if clause.len != 1: malformed("expected one local name for the TSX import")
      let localName = writer.importName(clause[0])
      bindings.addImportBinding(localName)
      if clause.tag == "namespace":
        writer.add "* as "
        if localName == "nim": writer.nimBindings = true
      writer.add localName
    of "named":
      if clause.len notin {1, 2}: malformed("expected an export name and an optional alias")
      let exportName = writer.importName(clause[0])
      let localName = if clause.len == 2: writer.importName(clause[1]) else: exportName
      writer.add "{ "
      writer.appendNamedImport(bindings, exportName, localName)
      writer.add " }"
    of "only":
      if clause.len == 0: malformed("expected at least one export name in TSX import")
      writer.add "{ "
      var index = 0
      while index < clause.len:
        if index > 0: writer.add ", "
        let exportName = writer.importName(clause[index])
        inc index
        var localName = exportName
        if index < clause.len and clause[index].kind == nfIdentifier and clause[index].text == "as":
          inc index
          if index == clause.len: malformed("expected an alias after as in TSX import")
          localName = writer.importName(clause[index])
          inc index
        writer.appendNamedImport(bindings, exportName, localName)
      writer.add " }"
    else: malformed("expected default, namespace, named, or only for a TSX import")
    writer.add " from "
  writer.appendJsString(specifier)
  writer.add ";\n"

proc appendLiteral(writer: var MarkupWriter; value: string; attribute: bool) =
  case writer.format
  of mfXml: writer.appendXml(value, attribute)
  of mfTsx: writer.add value

proc appendScalar(writer: var MarkupWriter; node: NifNode; attribute: bool) =
  const MaxSafeInteger = (1'i64 shl 53) - 1
  case node.kind
  of nfString, nfIdentifier, nfChar:
    let value = if node.kind == nfChar: $node.charValue else: node.text
    writer.checkString(value)
    case writer.format
    of mfXml: writer.appendXml(value, attribute)
    of mfTsx: writer.appendJsString(value)
  of nfInt:
    let value = node.intValue
    if writer.format == mfTsx and value notin -MaxSafeInteger .. MaxSafeInteger:
      malformed("integer exceeds the TSX safe integer range")
    writer.appendLiteral($value, attribute)
  of nfUInt:
    let value = node.uintValue
    if writer.format == mfTsx and value > uint64(MaxSafeInteger):
      malformed("integer exceeds the TSX safe integer range")
    writer.appendLiteral($value, attribute)
  of nfFloat:
    let value = node.floatValue
    if classify(value) in {fcInf, fcNegInf, fcNan}:
      raiseCodecError(nkeNonFiniteFloat, "markup requires finite numbers")
    writer.appendLiteral($value, attribute)
  of nfCompound:
    if not attribute or node.len != 0 or node.tag notin ["true", "false"]:
      malformed("expected a scalar markup value")
    writer.appendLiteral(node.tag, true)
  else: malformed("unsupported markup value")

proc appendNimBinding(writer: var MarkupWriter; node: NifNode) =
  if not writer.nimBindings:
    malformed("Nim bindings require a TSX module with a Nim JavaScript import")
  if node.len != 2 or node[0].kind != nfString or node[0].text != "nim" or
      node[1].kind != nfCompound:
    malformed("expected a ref or call in a NIF Nim binding")

  let binding = node[1]
  let operation = binding.tag
  if binding.len == 0 or binding[0].kind != nfIdentifier or
      operation notin ["ref", "call"] or (operation == "ref" and binding.len != 1):
    malformed("expected a Nim export name after ref or call")

  let name = binding[0].text
  writer.checkString(name)
  if not isJsName(name):
    malformed("invalid JavaScript name for a Nim export")

  writer.add "nim."
  writer.add name
  if operation == "call":
    writer.add '('
    for index in 1 ..< binding.len:
      if index > 1: writer.add ", "
      writer.appendScalar(binding[index], attribute = true)
    writer.add ')'

proc appendValue(writer: var MarkupWriter; node: NifNode; attribute = false) =
  if writer.format == mfXml:
    writer.appendScalar(node, attribute)
  else:
    writer.add '{'
    if node.isTag(".lang"): writer.appendNimBinding(node)
    elif writer.tsxModule and node.isTag("expr"):
      if node.len != 1 or node[0].kind != nfString or node[0].text.strip.len == 0:
        malformed("TSX expr requires one TypeScript expression string")
      let code = node[0].text
      writer.checkString(code)
      for _ in utf8Chars(code): discard
      writer.add code
      if "//" in code: writer.add '\n'
    else: writer.appendScalar(node, attribute)
    writer.add '}'

proc attributeName(node: NifNode): string =
  case node.kind
  of nfIdentifier, nfString: node.text
  of nfCompound:
    if node.len != 0: malformed("markup attribute name must be a leaf")
    node.tag
  else: malformed("invalid markup attribute name")

proc openElement(writer: var MarkupWriter; node: NifNode;
                 frames: var seq[ElementFrame]) =
  if frames.len >= writer.limits.maxNestingDepth:
    raiseCodecError(nkeNestingTooDeep, "markup nesting exceeds configured depth")
  if node.kind != nfCompound or node.tag == "kv":
    malformed("markup requires an element")
  let name = node.tag
  writer.checkName(name)
  writer.add '<'
  writer.add name
  var attributes: HashSet[string]
  var index = 0
  while index < node.len and node[index].isTag("kv"):
    let pair = node[index]
    if pair.len != 2: malformed("markup kv requires an attribute name and value")
    let key = attributeName(pair[0])
    writer.checkName(key, attribute = true)
    if attributes.containsOrIncl(key): malformed("duplicate markup attribute: " & key)
    writer.add ' '
    writer.add key
    writer.add '='
    writer.appendValue(pair[1], attribute = true)
    inc index
  if index == node.len:
    writer.add(if writer.format == mfXml: "/>" else: " />")
  else:
    writer.add '>'
    frames.add ElementFrame(node: node, name: name, nextChild: index)

proc renderElement(writer: var MarkupWriter; root: NifNode) =
  var frames: seq[ElementFrame]
  writer.openElement(root, frames)
  while frames.len > 0:
    let frame = frames[^1]
    if frame.nextChild == frame.node.len:
      writer.add "</"
      writer.add frame.name
      writer.add '>'
      discard frames.pop()
    else:
      let child = frame.node[frame.nextChild]
      inc frames[^1].nextChild
      if child.isTag("kv"): malformed("markup attributes must precede children")
      if child.kind == nfCompound and not child.isTag(".lang") and
          not (writer.tsxModule and child.isTag("expr")):
        writer.openElement(child, frames)
      else: writer.appendValue(child)

proc markupRoots(document: NifDocument; languages: openArray[string]): seq[NifNode] =
  for root in document:
    if root.kind != nfCompound: malformed("markup document requires element roots")
    case root.tag
    of ".nif27", ".indexat", ".index", ".vendor", ".platform", ".config": discard
    of ".lang":
      if root.len == 0 or root[0].kind != nfString or root[0].text notin languages:
        malformed("expected a .lang declaration for " & languages.join(", "))
      for index in 1 ..< root.len: result.add root[index]
    else: result.add root

proc rawTsxCode(writer: MarkupWriter; code: string): string =
  writer.checkString(code)
  for _ in utf8Chars(code): discard
  code

proc appendModuleBody(writer: var MarkupWriter; body: NifNode) =
  if body.len != 1 or body[0].kind != nfString:
    malformed("expected (module \"code\") with one TypeScript string")
  let code = writer.rawTsxCode(body[0].text)
  if writer.output.len != 0 and code.len != 0: writer.add '\n'
  writer.add code

proc renderMarkup(document: NifDocument; format: MarkupFormat; limits: CodecLimits;
                  asModule = false; nimModule = ""): string =
  validLimits(limits)
  var roots = markupRoots(document, ["html", "xml", "jsx", "tsx"])
  var writer = MarkupWriter(format: format, limits: limits, nimBindings: nimModule.len > 0)
  var imports: HashSet[string]
  var setup: string
  var hasSetup = false
  if writer.nimBindings:
    writer.checkString(nimModule)
    writer.add "import * as nim from "
    writer.appendJsString(nimModule)
    writer.add ";\n"
    imports.incl "nim"
  if roots.len == 1 and roots[0].isTag("tsx"):
    let module = roots[0]
    if asModule:
      writer.tsxModule = true
      roots.setLen(0)
      for index in 0 ..< module.len:
        let child = module[index]
        if child.isTag("import"):
          if roots.len != 0 or hasSetup: malformed("TSX imports must precede setup and elements")
          writer.appendImport(child, imports)
        elif child.isTag("setup"):
          if roots.len != 0 or hasSetup or child.len != 1 or child[0].kind != nfString:
            malformed("expected one TSX setup string before the component elements")
          hasSetup = true
          setup = writer.rawTsxCode(child[0].text)
        elif child.isTag("module"):
          if hasSetup or roots.len != 0 or index != module.len - 1:
            malformed("a TSX module body must follow imports and cannot include component nodes")
          writer.appendModuleBody(child)
          return move(writer.output)
        else: roots.add child
    elif module.len > 0 and module[0].kind == nfCompound and
        module[0].tag in ["import", "setup", "module"]:
      malformed("TSX imports, setup and module bodies require a TSX module")
  if roots.len == 0: malformed("markup document requires at least one element")
  if format == mfXml and roots.len != 1: malformed("XML requires one root element")
  if asModule:
    if writer.output.len > 0: writer.add '\n'
    writer.add "export default function "
    if "View" notin imports: writer.add "View"
    writer.add "() {\n"
    if hasSetup:
      writer.add setup
      writer.add '\n'
    writer.add "  return ("
  if roots.len > 1: writer.add "<>"
  for root in roots: writer.renderElement(root)
  if roots.len > 1: writer.add "</>"
  if asModule: writer.add ");\n}\n"
  move(writer.output)

proc renderXml*(document: NifDocument; limits = defaultCodecLimits()): string =
  ## Renders a NIF markup tree as UTF-8 XML 1.0.
  renderMarkup(document, mfXml, limits)

proc renderTsx*(document: NifDocument; limits = defaultCodecLimits()): string =
  ## Renders a NIF markup tree as a JSX expression for use in a TSX file.
  renderMarkup(document, mfTsx, limits)

proc renderTsxModule*(document: NifDocument; limits = defaultCodecLimits()): string =
  ## Renders a default-exported JSX component or a top-level TSX module body.
  renderMarkup(document, mfTsx, limits, asModule = true)

proc renderTsxModule*(document: NifDocument; nimModule: string;
                      limits = defaultCodecLimits()): string =
  ## Renders a TSX module that imports compiled Nim code.
  if nimModule.len == 0: malformed("expected a Nim JavaScript module specifier")
  renderMarkup(document, mfTsx, limits, asModule = true, nimModule = nimModule)

proc renderTsModule*(document: NifDocument; limits = defaultCodecLimits()): string =
  ## Renders a TypeScript module with imports followed by a top-level code string.
  validLimits(limits)
  let roots = markupRoots(document, ["ts"])
  if roots.len != 1 or not roots[0].isTag("ts"):
    malformed("expected one top-level ts node")
  let module = roots[0]
  if module.len == 0 or not module[module.len - 1].isTag("module"):
    malformed("expected a TypeScript module body after imports")
  var writer = MarkupWriter(format: mfTsx, limits: limits)
  var imports: HashSet[string]
  for index in 0 ..< module.len - 1:
    if not module[index].isTag("import"):
      malformed("only imports may precede a TypeScript module body")
    writer.appendImport(module[index], imports)
  writer.appendModuleBody(module[module.len - 1])
  move(writer.output)

proc nifToXml*(source: string; limits = defaultCodecLimits()): string =
  renderXml(parseNif(source, limits), limits)

proc nifToTsx*(source: string; limits = defaultCodecLimits()): string =
  renderTsx(parseNif(source, limits), limits)

proc nifToTsxModule*(source: string; limits = defaultCodecLimits()): string =
  renderTsxModule(parseNif(source, limits), limits)

proc nifToTsxModule*(source, nimModule: string; limits = defaultCodecLimits()): string =
  renderTsxModule(parseNif(source, limits), nimModule, limits)

proc nifToTsModule*(source: string; limits = defaultCodecLimits()): string =
  renderTsModule(parseNif(source, limits), limits)

proc bifToXml*(source: string; limits = defaultCodecLimits()): string =
  renderXml(parseBifTree(source, limits), limits)

proc bifToTsx*(source: string; limits = defaultCodecLimits()): string =
  renderTsx(parseBifTree(source, limits), limits)

proc bifToTsxModule*(source: string; limits = defaultCodecLimits()): string =
  renderTsxModule(parseBifTree(source, limits), limits)

proc bifToTsxModule*(source, nimModule: string; limits = defaultCodecLimits()): string =
  renderTsxModule(parseBifTree(source, limits), nimModule, limits)

proc bifToTsModule*(source: string; limits = defaultCodecLimits()): string =
  renderTsModule(parseBifTree(source, limits), limits)
