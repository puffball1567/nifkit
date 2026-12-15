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

  test "plans TypeScript and TSX import graphs with output-specific extensions":
    let directory = createTempDir("nifkit-ts-mixed-project-", "")
    defer: removeDir(directory)
    writeFile(directory / "logic.nim", "discard\n")
    writeFile(directory / "Counter.nif", """(.lang "tsx")
(tsx (import (nif "./counter.logic.nif") (only count)) (p (expr "count")))""")
    let helper = directory / "counter.logic.nif"
    writeFile(helper, r"""(.lang "ts")
(ts
  (import (nim "./logic.nim") (only initialCount as initial))
  (module "export const count: number = initial\28\29"))""")
    let first = planTsxProject(directory, "Counter.nif")
    check first.entry == "src/Counter.tsx"
    check "import { count } from \"./counter.logic.ts\";" in first.tsx[first.entry]
    check first.tsx["src/counter.logic.ts"] ==
      "import { initialCount as initial } from \"./logic.js\";\n\nexport const count: number = initial()"
    check first.modules == @[
      NimJsModule(path: expandFilename(directory / "logic.nim"), output: "src/logic.js")]

    writeFile(helper, readFile(helper).replace("(ts\n", "(ts\n  (output \"shared/state/counter.ts\")\n"))
    let moved = planTsxProject(directory, "Counter.nif")
    check "import { count } from \"../shared/state/counter.ts\";" in moved.tsx[moved.entry]
    let helperEntry = planTsxProject(directory, "counter.logic.nif")
    check helperEntry.entry == "shared/state/counter.ts"
    check "from \"../../src/logic.js\";" in helperEntry.tsx[helperEntry.entry]

  test "rejects language and output-extension mismatches":
    let directory = createTempDir("nifkit-ts-mismatch-", "")
    defer: removeDir(directory)
    for input in ["""(.lang "ts") (tsx (p))""",
                  """(.lang "tsx") (ts (module "export const sample = 1"))""",
                  """(.lang "ts") (.lang "tsx") (ts (module ""))""",
                  """(ts (output "src/sample.tsx") (module ""))""",
                  """(tsx (output "src/sample.ts") (p))"""]:
      writeFile(directory / "sample.nif", input)
      expect ValueError: discard planTsxProject(directory, "sample.nif")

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
