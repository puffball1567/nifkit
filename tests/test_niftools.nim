import std/[os, osproc, tables, tempfiles, unittest]
import ../src/nifkit
import ../src/nifkit/markup
import ../src/nifkit/tsx_project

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

  test "round-trips a top-level TSX module with file-aware imports":
    const source = r"""(.nif27)
(.lang "tsx")
(tsx
  (import "vitest" (only expect))
  (import (nif "./Counter.nif") (default Counter))
  (import (nim "./logic.nim") (only nextCount))
  (module "export const view = <Counter />\nexpect\28nextCount\280\29\29.toBe\281\29\n"))
"""
    let tool = referenceTool()
    let scratch = createTempDir("nifkit-tsx-module-interop-", "")
    defer: removeDir(scratch)
    let entry = "Counter.test.nif"
    let sourceFile = scratch / entry
    let referenceBif = scratch / "reference.bif"
    let renderedNif = scratch / "rendered.nif"
    writeFile(sourceFile, source)
    writeFile(scratch / "Counter.nif", "(tsx (button))")
    writeFile(scratch / "logic.nim", "discard\n")
    let original = planTsxProject(scratch, entry)

    convert(tool, "nif2bif", sourceFile, referenceBif)
    convert(tool, "bif2nif", referenceBif, renderedNif)
    writeFile(sourceFile, readFile(renderedNif))
    let exchanged = planTsxProject(scratch, entry)
    check exchanged.entry == original.entry
    check exchanged.tsx == original.tsx
    check exchanged.modules == original.modules

  test "preserves TypeScript module bodies and output extensions":
    const source = r"""(.nif27)
(.lang "ts")
(ts
  (import (nif "./Counter.nif") (default Counter))
  (module "export type CounterView = typeof Counter\n"))
"""
    let tool = referenceTool()
    let scratch = createTempDir("nifkit-ts-interop-", "")
    defer: removeDir(scratch)
    let entry = "counter.types.nif"
    let sourceFile = scratch / entry
    let referenceBif = scratch / "reference.bif"
    let renderedNif = scratch / "rendered.nif"
    writeFile(sourceFile, source)
    writeFile(scratch / "Counter.nif", "(tsx (button))")
    let original = planTsxProject(scratch, entry)
    require original.entry == "src/counter.types.ts"
    check original.tsx[original.entry] ==
      "import Counter from \"./Counter.tsx\";\n\nexport type CounterView = typeof Counter\n"
    convert(tool, "nif2bif", sourceFile, referenceBif)
    convert(tool, "bif2nif", referenceBif, renderedNif)
    writeFile(sourceFile, readFile(renderedNif))
    let exchanged = planTsxProject(scratch, entry)
    check exchanged.entry == original.entry
    check exchanged.tsx == original.tsx
