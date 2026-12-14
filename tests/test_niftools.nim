import std/[os, osproc, tempfiles, unittest]
import ../src/nifkit
import ../src/nifkit/markup

proc referenceTool(): string =
  result = findExe(getEnv("NIFTOOLS", "niftools"))
  if result.len == 0:
    raise newException(IOError, "Set NIFTOOLS to the path of Nimony's niftools executable")

proc convert(tool, command, input, output: string) =
  let (message, exitCode) = execCmdEx(quoteShellCommand([tool, command, input, output]))
  if exitCode != 0:
    raise newException(IOError, message)

proc checkBif(bif, canonical, globalSymbol: string) =
  check bifToNif(bif) == canonical
  let document = parseBif(bif)
  require document.index.len == 1
  let entry = document.index[0]
  check document.syms[int(entry.symbolId) - 1] == globalSymbol
  check entry.visibility == 1

suite "Nimony niftools interoperability":
  test "round-trips abbreviated global symbols and identifiers with escaped dots":
    const
      source = r"(root :foo.0. foo.0. field\2Ename)"
      canonical = r"(root :foo.0.sample foo.0.sample field\2Ename)"
      globalSymbol = "foo.0.sample"
    let tool = referenceTool()
    let scratch = createTempDir("nifkit-interop-", "")
    defer: removeDir(scratch)
    let sourceFile = scratch / "sample.s.nif"
    let referenceBif = scratch / "reference.bif"
    let kitBif = scratch / "kit.bif"
    let renderedNif = scratch / "rendered.nif"
    let roundTripBif = scratch / "round-trip.bif"

    writeFile(sourceFile, "(.nif27)\n" & source & "\n")
    convert(tool, "nif2bif", sourceFile, referenceBif)
    let referenceBytes = readFile(referenceBif)
    checkBif(referenceBytes, canonical, globalSymbol)

    let kitBytes = nifToBif(source, moduleSuffix = "sample")
    checkBif(kitBytes, canonical, globalSymbol)
    check nifToBif(bifToNif(referenceBytes)) == kitBytes
    writeFile(kitBif, kitBytes)

    convert(tool, "bif2nif", kitBif, renderedNif)
    convert(tool, "nif2bif", renderedNif, roundTripBif)
    checkBif(readFile(roundTripBif), canonical, globalSymbol)

  test "preserves TSX imports and nested Nim bindings with a standalone lang declaration":
    const source = """(.nif27)
(.lang "tsx")
(tsx
  (import "./button.js" (default Button))
  (import "\40example/ui" (named Frame))
  (import "./logic.mjs" (namespace nim))
  (setup "const label = String\283\29")
  (Frame (Button (kv onClick (.lang "nim" (ref handleClick)))
    (.lang "nim" (call label "nifkit")) (expr "label"))))"""
    let tool = referenceTool()
    let scratch = createTempDir("nifkit-markup-interop-", "")
    defer: removeDir(scratch)
    let sourceFile = scratch / "view.nif"
    let referenceBif = scratch / "reference.bif"
    let kitBif = scratch / "kit.bif"
    let renderedNif = scratch / "rendered.nif"
    let expected = nifToTsxModule(source)

    writeFile(sourceFile, source & "\n")
    convert(tool, "nif2bif", sourceFile, referenceBif)
    check bifToTsxModule(readFile(referenceBif)) == expected

    writeFile(kitBif, nifToBif(source))
    convert(tool, "bif2nif", kitBif, renderedNif)
    check nifToTsxModule(readFile(renderedNif)) == expected
