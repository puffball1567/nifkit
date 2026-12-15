import std/[strutils, unittest, xmlparser, xmltree]
import ../src/nifkit
import ../src/nifkit/[document, markup]

suite "NIF markup export":
  test "renders the same markup from NIF, BIF and edited trees":
    let source = "(.nif27)\n(.lang \"html\")\n" &
      "(article (kv (id) \"intro\") (h1 \"こんにちは\") (p \"One \" (em \"two\") \" three\"))"
    let xml = "<article id=\"intro\"><h1>こんにちは</h1><p>One <em>two</em> three</p></article>"
    let tsx = "<article id={\"intro\"}><h1>{\"こんにちは\"}</h1><p>{\"One \"}<em>{\"two\"}</em>{\" three\"}</p></article>"
    check nifToXml(source) == xml
    check nifToTsx(source) == tsx
    let binary = nifToBif(source)
    check bifToXml(binary) == xml
    check bifToTsx(binary) == tsx
    let doc = parseBifTree(binary)
    doc[2][1][0].text = "Hello"
    check doc.renderXml() == xml.replace("こんにちは", "Hello")
    check doc.renderTsx() == tsx.replace("こんにちは", "Hello")

  test "escapes XML data and preserves mixed text and attribute whitespace":
    let source = r"""(.lang "xml" (項目 (kv "xml:lang" "ja") (kv "data-id" "a\22&<>\t\n\r") "前<&>\5D\5D>\r" (項) "後"))"""
    let output = nifToXml(source)
    check output == "<項目 xml:lang=\"ja\" data-id=\"a&quot;&amp;&lt;&gt;&#9;&#10;&#13;\">前&lt;&amp;&gt;]]&gt;&#13;<項/>後</項目>"
    let xml = parseXml(output)
    check xml.attr("data-id") == "a\"&<>\t\n\r"
    check xml.innerText == "前<&>]]>\r後"

  test "renders TSX strings, numeric values, boolean props and fragments":
    let source = r"""(.lang "tsx" (UI\2ECard (kv "data-id" "\22\5C\7Bx\7D\n") (kv count 3u) (kv visible (false)) "\7Bliteral\7D" -1.5) (br))"""
    check nifToTsx(source) ==
      r"""<><UI.Card data-id={"\"\\{x}\n"} count={3} visible={false}>{"{literal}"}{-1.5}</UI.Card><br /></>"""
    check nifToTsx(r"""(div "a\00b")""") == r"""<div>{"a\u0000b"}</div>"""
    check nifToTsx("(div \"a\u2028b\")") == r"""<div>{"a\u2028b"}</div>"""
    check nifToXml("(root (kv active (true)) 18446744073709551615u)") ==
      "<root active=\"true\">18446744073709551615</root>"

  test "imports Nim exports for TSX attributes and children":
    let source = r"""(.lang "tsx"
      (button (kv onClick (.lang "nim" (ref handleClick)))
        (.lang "nim" (call label "NIF\22\5C" 3 (true)))
        (.lang "nim" (call clickCount))))"""
    let expected = "import * as nim from \"./logic.mjs\";\n\n" &
      "export default function View() {\n  return " &
      "(<button onClick={nim.handleClick}>{nim.label(\"NIF\\\"\\\\\", 3, true)}" &
      "{nim.clickCount()}</button>);\n}\n"
    check nifToTsxModule(source, "./logic.mjs") == expected
    check bifToTsxModule(nifToBif(source), "./logic.mjs") == expected
    let doc = parseNif(source)
    check doc.renderTsxModule("./logic.mjs") == expected
    expect NifKitError: discard doc.renderTsx()
    expect NifKitError: discard doc.renderXml()

  test "validates binding forms and escapes the import specifier":
    for expression in ["(.lang \"nim\" \"count++\")", "(.lang \"nim\" (call))",
                       "(.lang \"nim\" (ref label 1))", "(.lang \"nim\" (run label))",
                       r"""(.lang "nim" (call a\2Eb))""",
                       r"""(.lang "nim" (call a\29))""",
                       "(.lang \"ts\" (call label))",
                       "(.lang \"nim\" (call label (div)))"]:
      expect NifKitError:
        discard nifToTsxModule("(div " & expression & ")", "./logic.mjs")
    let doc = parseNif("(div)")
    expect NifKitError: discard doc.renderTsxModule("")
    check doc.renderTsxModule("./a\"b\\c.mjs").startsWith(
      "import * as nim from \"./a\\\"b\\\\c.mjs\";\n")
    var limits = defaultCodecLimits()
    limits.maxOutputBytes = doc.renderTsxModule("./logic.mjs").len - 1
    expect NifKitError: discard doc.renderTsxModule("./logic.mjs", limits)

  test "renders JavaScript imports and Nim bindings declared in NIF":
    let source = """(.nif27)
(.lang "tsx")
(tsx
  (import "./button.js" (default Button))
  (import "\40example/ui" (named Card Panel))
  (import "./logic.mjs" (namespace nim))
  (import "./site.css")
  (Panel (Button (kv onClick (.lang "nim" (ref handleClick))) "Run")))"""
    let expected = "import Button from \"./button.js\";\n" &
      "import { Card as Panel } from \"@example/ui\";\n" &
      "import * as nim from \"./logic.mjs\";\nimport \"./site.css\";\n\n" &
      "export default function View() {\n" &
      "  return (<Panel><Button onClick={nim.handleClick}>{\"Run\"}</Button></Panel>);\n}\n"
    check nifToTsxModule(source) == expected
    check parseNif(source).renderTsxModule() == expected
    check bifToTsxModule(nifToBif(source)) == expected
    expect NifKitError: discard nifToTsxModule(source, "./other-logic.mjs")
    expect NifKitError: discard nifToTsx(source)

  test "allows an imported View name and escapes import specifiers":
    let source = r"""(tsx (import "./a\22b\5Cc.js" (named View)) (View))"""
    check nifToTsxModule(source) ==
      "import { View } from \"./a\\\"b\\\\c.js\";\n\nexport default function () {\n  return (<View />);\n}\n"
    check nifToTsxModule("(div)") == "export default function View() {\n  return (<div />);\n}\n"

  test "renders grouped imports, a component body, and embedded expressions":
    let source = r"""(.nif27)
(.lang "tsx")
(tsx
  (import "react" (only useState useMemo as memo))
  (setup "const count = 0\nconst handleClick = \28\29 => save\28count\29")
  (button (kv onClick (expr "handleClick")) (expr "count")))"""
    let output = nifToTsxModule(source)
    check output == "import { useState, useMemo as memo } from \"react\";\n\n" &
      "export default function View() {\nconst count = 0\nconst handleClick = () => save(count)\n" &
      "  return (<button onClick={handleClick}>{count}</button>);\n}\n"
    check bifToTsxModule(nifToBif(source)) == output
    expect NifKitError: discard nifToTsxModule(r"""(tsx (import "pkg" (only x as)) (p))""")
    expect NifKitError: discard nifToTsxModule(r"""(tsx (p) (setup "const x = 1"))""")

  test "renders imports and top-level code without a component wrapper":
    let source = r"""(.nif27)
(.lang "tsx")
(tsx
  (import "vitest" (only describe it))
  (import "\40testing-library/react" (only render))
  (import "./Counter.tsx" (default Counter))
  (module "describe\28\22Counter\22, \28\29 => \7B\n  it\28\22renders\22, \28\29 => render\28<Counter />\29\29\n\7D\29\n"))"""
    let expected = "import { describe, it } from \"vitest\";\n" &
      "import { render } from \"@testing-library/react\";\n" &
      "import Counter from \"./Counter.tsx\";\n\n" &
      "describe(\"Counter\", () => {\n  it(\"renders\", () => render(<Counter />))\n})\n"
    check nifToTsxModule(source) == expected
    check parseNif(source).renderTsxModule() == expected
    check bifToTsxModule(nifToBif(source)) == expected
    check nifToTsxModule("""(tsx (module "export const sample = <div />"))""") ==
      "export const sample = <div />"
    expect NifKitError: discard nifToTsx(source)

  test "rejects invalid top-level TSX module bodies":
    for source in ["""(tsx (module))""",
                   """(tsx (module (call)))""",
                   """(tsx (module "a" "b"))""",
                   """(tsx (module "a") (module "b"))""",
                   """(tsx (setup "a") (module "b"))""",
                   """(tsx (p) (module "a"))""",
                   """(tsx (module "a") (p))""",
                   """(tsx (module "a") (import "pkg"))"""]:
      expect NifKitError: discard nifToTsxModule(source)
    let doc = parseNif("""(tsx (module "const example = 0"))""")
    var limits = defaultCodecLimits()
    limits.maxOutputBytes = "const example = 0".len - 1
    expect NifKitError: discard doc.renderTsxModule(limits)
    limits = defaultCodecLimits()
    limits.maxStringBytes = "const example = 0".len - 1
    expect NifKitError: discard doc.renderTsxModule(limits)
    doc[0][0][0].text = "\xFF"
    expect NifKitError: discard doc.renderTsxModule()

  test "renders plain TypeScript modules from NIF and BIF":
    let source = r"""(.nif27)
(.lang "ts")
(ts
  (import "\40acme/math" (only sum as total))
  (module "export const answer: number = total\2820, 22\29\n"))"""
    let expected = "import { sum as total } from \"@acme/math\";\n\n" &
      "export const answer: number = total(20, 22)\n"
    check nifToTsModule(source) == expected
    check parseNif(source).renderTsModule() == expected
    check bifToTsModule(nifToBif(source)) == expected
    check nifToTsModule("""(ts (module "export type Count = number"))""") ==
      "export type Count = number"
    expect NifKitError: discard nifToTsxModule(source)

  test "rejects invalid TypeScript module structure":
    for source in ["""(.lang "tsx") (ts (module "code"))""",
                   """(tsx (module "code"))""",
                   """(ts)""",
                   """(ts (import "pkg"))""",
                   """(ts (module))""",
                   """(ts (module (call)))""",
                   """(ts (setup "code") (module "other"))""",
                   """(ts (module "code") (import "pkg"))""",
                   """(ts (module "code") (module "other"))"""]:
      expect NifKitError: discard nifToTsModule(source)
    let doc = parseNif(r"""(ts (module "export \7B\7D"))""")
    var limits = defaultCodecLimits()
    limits.maxOutputBytes = "export {}".len - 1
    expect NifKitError: discard doc.renderTsModule(limits)

  test "rejects malformed imports and duplicate local names":
    for source in [r"""(tsx (import "" (default A)) (A))""",
                   r"""(tsx (import "pkg" (default A B)) (A))""",
                   r"""(tsx (import "pkg" (named class)) (div))""",
                   r"""(tsx (import "pkg" (named Name A\2EB)) (div))""",
                   r"""(tsx (import "a" (default A)) (import "b" (named B A)) (A))""",
                   r"""(tsx (A) (import "a" (default A)))""",
                   r"""(tsx (import "a"))"""]:
      expect NifKitError: discard nifToTsxModule(source)

  test "rejects malformed markup and target-specific names":
    for source in ["", "42", "(.lang \"nim\") (root)", "(kv (x) 1)",
                   "(root (kv (x)))", "(root (kv (x) 1) (kv x 2))",
                   "(root \"child\" (kv (x) 1))", "(root (kv (x) (call)))",
                   "(root :foo.0.other)", r"(root (\3Cbad))"]:
      expect NifKitError: discard nifToXml(source)
      expect NifKitError: discard nifToTsx(source)
    expect NifKitError: discard nifToXml("(one) (two)")
    expect NifKitError: discard nifToXml(r"(prefix\3Ael)")
    expect NifKitError: discard nifToTsx(r"""(root (kv "bad.prop" "text"))""")
    expect NifKitError: discard nifToTsx("(root 9007199254740992u)")

  test "validates UTF-8 and XML 1.0 characters":
    for value in ["\xFF", "\xE0\x80\xA1", "\xED\xA0\x80", "\xF4\x90\x80\x80"]:
      let doc = parseNif("(root \"text\")")
      doc[0][0].text = value
      expect NifKitError: discard doc.renderXml()
      expect NifKitError: discard doc.renderTsx()
    expect NifKitError: discard nifToXml(r"""(root "\00")""")

  test "observes parse, output and nesting budgets":
    var limits = defaultCodecLimits()
    let doc = parseNif("(child \"<&>\")")
    limits.maxOutputBytes = "<child>&lt;&amp;&gt;</child>".len
    check doc.renderXml(limits).len == limits.maxOutputBytes
    dec limits.maxOutputBytes
    expect NifKitError: discard doc.renderXml(limits)
    limits.maxOutputBytes = 4
    expect NifKitError: discard doc.renderTsx(limits)
    limits = defaultCodecLimits()
    limits.maxInputBytes = 4
    expect NifKitError: discard nifToXml("(child)", limits)
    limits = defaultCodecLimits()
    limits.maxNestingDepth = 1
    let nested = parseNif("(root (child))")
    expect NifKitError: discard nested.renderTsx(limits)
    limits = defaultCodecLimits()
    limits.maxStringBytes = 4
    expect NifKitError: discard doc.renderXml(limits)
    let deep = parseNif(repeat("(a", 4096) & repeat(')', 4096))
    check deep.renderXml().len == 4095 * "<a></a>".len + "<a/>".len
