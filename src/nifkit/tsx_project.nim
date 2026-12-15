## File-aware TypeScript and TSX import resolution.
import std/[os, strutils, tables]
import ./[codec_limits, document, markup]

type
  TsxDocumentLoader* = proc(path: string): NifDocument {.closure.}
  NimJsModule* = object
    path*, output*: string
  View = object
    output: string
    tree: NifDocument
  NimImport = object
    source, fromOutput: string
    node: NifNode
    tree: NifDocument
  TsxProject* = object
    entry*: string
    ## Generated TypeScript and TSX, keyed by output path.
    tsx*: OrderedTable[string, string]
    modules*: seq[NimJsModule]
  Planner = object
    root: string
    load: TsxDocumentLoader
    views: OrderedTable[string, View]
    nimOutputs: OrderedTable[string, string]
    nimImports: seq[NimImport]
    owners: Table[string, string]

proc invalid(message: string) {.noreturn.} =
  raiseCodecError(nkeMalformedInput, message)

proc isTag(node: NifNode; tag: string): bool =
  node.kind == nfCompound and node.tag == tag

proc pathInRoot(root, path: string): string =
  let normalized = path.normalizedPath()
  let relative = relativePath(normalized, root, '/')
  if relative == "." or relative == ".." or relative.startsWith("../") or relative.isAbsolute:
    invalid("path must point to a file inside " & root & ": " & path)
  relative

proc portablePath(value: string): string =
  if value.len == 0 or value.isAbsolute or '\\' in value or ':' in value or '\0' in value:
    invalid("expected a nonempty relative path using forward slashes")
  value

proc inputPath(root, directory, value, extension: string): string =
  let path = (directory / portablePath(value)).normalizedPath()
  discard pathInRoot(root, path)
  if path.splitFile.ext != extension or not fileExists(path):
    invalid("expected an existing " & extension & " file: " & path)
  let resolved = expandFilename(path)
  discard pathInRoot(expandFilename(root), resolved)
  resolved

proc sourceOutput(root, path: string; defaultExtension: string): string =
  "src/" & pathInRoot(root, path).changeFileExt(defaultExtension)

proc outputPath(value: string; extensions: openArray[string]): string =
  let base = absolutePath(".")
  result = pathInRoot(base, base / portablePath(value))
  if result.splitFile.ext notin extensions:
    invalid("unexpected generated file extension: " & value)

proc outputDirective(node: NifNode; extensions: openArray[string]): string =
  if not node.isTag("output") or node.len != 1 or node[0].kind != nfString:
    invalid("expected (output \"path\")")
  outputPath(node[0].text, extensions)

proc claim(planner: var Planner; output, source: string) =
  if output in planner.owners and planner.owners[output] != source:
    invalid("both " & planner.owners[output] & " and " & source & " emit " & output)
  planner.owners[output] = source

proc importPath(fromOutput, toOutput: string): string =
  let base = absolutePath(".")
  let specifier = relativePath(base / toOutput, base / fromOutput.parentDir, '/')
  if specifier.startsWith("../"): specifier else: "./" & specifier

proc moduleNode(tree: NifDocument): NifNode =
  var found = false
  var language: string
  for root in tree:
    if root.kind == nfCompound and root.tag in ["ts", "tsx"]:
      if found: invalid("expected one ts or tsx module per file")
      result = root
      found = true
    elif root.isTag(".lang"):
      if root.len != 1 or root[0].kind != nfString or root[0].text notin ["ts", "tsx"]:
        invalid("expected a standalone (.lang \"ts\") or (.lang \"tsx\") declaration")
      if language.len != 0 and language != root[0].text:
        invalid("conflicting TypeScript language declarations")
      language = root[0].text
    elif not (root.kind == nfCompound and root.tag in
        [".nif27", ".index", ".indexat", ".vendor", ".platform", ".config"]):
      invalid("expected a top-level ts or tsx module")
  if not found: invalid("expected a top-level ts or tsx module")
  if language.len != 0 and language != result.tag:
    invalid("the .lang declaration must match the " & result.tag & " node")

proc planView(planner: var Planner; source: string): string =
  if source in planner.views: return planner.views[source].output
  let tree = newNifDocument()
  let parsed = planner.load(source)
  for root in parsed: tree.add tree.cloneSubtree(root)
  let node = moduleNode(tree)
  let extension = "." & node.tag
  result = sourceOutput(planner.root, source, extension)
  var outputSeen = false
  for index in countdown(node.len - 1, 0):
    if node[index].isTag("output"):
      if outputSeen: invalid("duplicate output directive: " & source)
      result = outputDirective(node[index], [extension])
      discard node.remove(index)
      outputSeen = true
  planner.claim(result, source)
  planner.views[source] = View(output: result, tree: tree)

  for index in 0 ..< node.len:
    let child = node[index]
    if not child.isTag("import") or child.len == 0 or child[0].kind != nfCompound:
      continue
    let reference = child[0]
    if reference.len == 0 or reference[0].kind != nfString:
      invalid("expected a source path in " & source)
    let path = reference[0].text
    case reference.tag
    of "nif":
      if reference.len != 1: invalid("a NIF import takes one source path")
      let imported = inputPath(planner.root, source.parentDir, path, ".nif")
      let destination = planner.planView(imported)
      child[0] = tree.newString(importPath(result, destination))
    of "nim":
      if reference.len notin {1, 2}: invalid("a Nim import takes a source path and optional output")
      let imported = inputPath(planner.root, source.parentDir, path, ".nim")
      if reference.len == 2:
        let destination = outputDirective(reference[1], [".js", ".mjs"])
        let previous = planner.nimOutputs.getOrDefault(imported)
        if previous.len != 0 and previous != destination:
          invalid("conflicting output paths for " & imported)
        planner.nimOutputs[imported] = destination
      elif imported notin planner.nimOutputs:
        planner.nimOutputs[imported] = ""
      planner.nimImports.add NimImport(source: imported, fromOutput: result, node: child, tree: tree)
    else: invalid("expected a nif or nim source in " & source)

proc planTsxProject*(root, entry: string; load: TsxDocumentLoader): TsxProject =
  ## Resolves typed imports and renders TypeScript and TSX artifacts in memory.
  var planner = Planner(root: expandFilename(root), load: load)
  let path = inputPath(planner.root, planner.root, entry, ".nif")
  result.entry = planner.planView(path)
  for source, output in planner.nimOutputs.mpairs:
    if output.len == 0: output = sourceOutput(planner.root, source, ".js")
    planner.claim(output, source)
    result.modules.add NimJsModule(path: source, output: output)
  for reference in planner.nimImports:
    let destination = planner.nimOutputs[reference.source]
    reference.node[0] = reference.tree.newString(importPath(reference.fromOutput, destination))
  for _, view in planner.views:
    result.tsx[view.output] = if view.output.endsWith(".ts"):
      view.tree.renderTsModule()
    else:
      view.tree.renderTsxModule()

proc planTsxProject*(root, entry: string): TsxProject =
  ## Reads standard NIF source files. A caller may supply a loader for editing syntax.
  planTsxProject(root, entry, proc(path: string): NifDocument = parseNif(readFile(path)))
