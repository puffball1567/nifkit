import std/[os, strutils, tables, tempfiles, unittest]
import ../src/nifkit/tsx_project

suite "file-aware TSX conversion":
  test "resolves source imports from each file and uses the referenced outputs":
    let directory = createTempDir("nifkit-tsx-project-", "")
    defer: removeDir(directory)
    createDir(directory / "views")
    createDir(directory / "components")
    writeFile(directory / "logic.nim", "discard\n")
    writeFile(directory / "views/Home.nif", """(.nif27)
(.lang "tsx")
(tsx
  (output "src/pages/Home.tsx")
  (import (nif "../components/Button.nif") (default Button))
  (import (nim "../logic.nim" (output "src/logic/handler.js")) (only handleClick as save))
  (Button (kv onClick (expr "save"))))""")
    let button = directory / "components/Button.nif"
    writeFile(button, """(tsx
  (output "src/ui/Button.tsx")
  (import (nim "../logic.nim") (only label))
  (button (expr "label")))""")

    let plan = planTsxProject(directory, "views/Home.nif")
    check plan.entry == "src/pages/Home.tsx"
    check plan.modules == @[
      NimJsModule(path: expandFilename(directory / "logic.nim"), output: "src/logic/handler.js")]
    check "import Button from \"../ui/Button.tsx\";" in plan.tsx[plan.entry]
    check "import { handleClick as save } from \"../logic/handler.js\";" in plan.tsx[plan.entry]
    check "import { label } from \"../logic/handler.js\";" in plan.tsx["src/ui/Button.tsx"]
    check not dirExists(directory / "src")

    writeFile(button, readFile(button).replace("src/ui/Button.tsx", "src/ui/actions/Button.tsx"))
    let moved = planTsxProject(directory, "views/Home.nif")
    check "import Button from \"../ui/actions/Button.tsx\";" in moved.tsx[moved.entry]

  test "keeps compound extensions for components and top-level modules":
    let directory = createTempDir("nifkit-tsx-extensions-", "")
    defer: removeDir(directory)
    for name in ["Counter", "Counter.test", "Counter.spec", "Counter.stories", "Counter.mobile"]:
      let entry = name & ".nif"
      let source = if name == "Counter":
        "(tsx (div))"
      else:
        """(tsx (module "export const sample = <div />"))"""
      writeFile(directory / entry, source)
      let plan = planTsxProject(directory, entry)
      check plan.entry == "src/" & name & ".tsx"
      check plan.tsx.hasKey(plan.entry)

  test "plans all import kinds from a top-level module with an explicit destination":
    let directory = createTempDir("nifkit-tsx-test-module-", "")
    defer: removeDir(directory)
    writeFile(directory / "Counter.nif", "(tsx (button))")
    writeFile(directory / "logic.nim", "discard\n")
    writeFile(directory / "Counter.test.nif", r"""(.lang "tsx")
(tsx
  (output "tests/ui/Counter.spec.tsx")
  (import (nif "./Counter.nif") (default Counter))
  (import (nim "./logic.nim" (output "src/logic/counter.mjs")) (only nextCount as step))
  (import "vitest" (only it expect))
  (import "./helper.ts" (only helper))
  (module "export const example = <Counter />"))""")
    let plan = planTsxProject(directory, "Counter.test.nif")
    check plan.entry == "tests/ui/Counter.spec.tsx"
    check plan.tsx[plan.entry] == "import Counter from \"../../src/Counter.tsx\";\n" &
      "import { nextCount as step } from \"../../src/logic/counter.mjs\";\n" &
      "import { it, expect } from \"vitest\";\n" &
      "import { helper } from \"./helper.ts\";\n\nexport const example = <Counter />"
    check plan.tsx["src/Counter.tsx"].startsWith("export default function View()")
    check plan.modules == @[
      NimJsModule(path: expandFilename(directory / "logic.nim"), output: "src/logic/counter.mjs")]

  test "rejects other dialects, missing sources, escaped output paths and collisions":
    let directory = createTempDir("nifkit-tsx-errors-", "")
    defer: removeDir(directory)
    writeFile(directory / "B.nif", "(tsx (output \"src/A.tsx\") (section))")
    for input in ["(.lang \"json\") (tsx (p))",
                  "(tsx (import (nif \"./missing.nif\") (default B)) (B))",
                  "(tsx (output \"../A.tsx\") (p))",
                  "(tsx (output \"src/A.tsx\") (import (nif \"./B.nif\") (default B)) (B))"]:
      writeFile(directory / "A.nif", input)
      expect ValueError: discard planTsxProject(directory, "A.nif")
