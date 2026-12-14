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
