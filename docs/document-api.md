# Editable NIF/BIF documents

The document API reads NIF text and BIF v5 into the same language-neutral tree.
It supports inspection, preorder traversal, editing, cloning, and canonical
output. It does not interpret tags, resolve program symbols, or compile code.

```nim
import nifkit/document

let doc = parseNif("(record title \"before\" count 1)")
let record = doc[0]
record[1].text = "after"

for node in doc.walk():
  if node.kind == nfInt:
    node.intValue = node.intValue + 1

record.add doc.newString("added")
doAssert doc.renderNif() == "(record title \"after\" count 2 \"added\")"

let binary = doc.renderBif()
let loaded = parseBifTree(binary)
doAssert loaded.renderNif() == doc.renderNif()
```

Import `nifkit/document` to opt into the tree API. Add `import nifkit` when the
existing codec or typed APIs are also needed. The legacy `nifkit` umbrella does
not re-export the new node operations, preserving its existing namespace.
The existing `parseBif` still returns `BifDocument`, the low-level token/pool
representation. `parseBifTree` is the new editable-tree entry point.

For text from `sample.nif` or `sample.s.nif`, pass `moduleSuffix = "sample"` to
`parseNif` or `validateNif` when the source uses abbreviated global symbols such
as `foo.0.`. The parsed symbol name is `foo.0.sample`.

## Node access

`document.len` is the number of roots; `document[index]` returns a root handle.
`node.len` is the number of children, or zero for an atom. `node[index]` accesses
a compound's children. Both `for root in document` and `for child in node` keep
document order. `document.walk()` visits all roots and descendants in preorder;
`node.walk()` visits that node and its descendants.

| Kind | Value access | Detached-node constructor |
| --- | --- | --- |
| `nfEmpty` | No value | `document.newEmpty()` |
| `nfChar` | `charValue` | `document.newChar(value)` |
| `nfString` | `text` | `document.newString(value)` |
| `nfInt` | `intValue` (`int64`) | `document.newInt(value)` |
| `nfUInt` | `uintValue` (`uint64`) | `document.newUInt(value)` |
| `nfFloat` | `floatValue` (`float64`) | `document.newFloat(value)` |
| `nfIdentifier` | `text` | `document.newIdentifier(value)` |
| `nfSymbol` | `text` | `document.newSymbol(value)` |
| `nfSymbolDef` | `text` | `document.newSymbolDef(value)` |
| `nfCompound` | `tag` and indexed children | `document.newCompound(tag)` |

Values and tags have matching setters. Reading or writing the wrong value kind
raises `NifKitError` with `nkeTypeMismatch`. Empty identifiers, invalid symbol
or directive names, invalid handles, and out-of-range indexes raise structured
errors. A node's kind is fixed; replace the node to change its kind.

Strings, names, and character values are bytes, with no UTF-8 requirement.
Characters contain exactly one byte. Escaped source spellings are decoded on
input and escaped as needed on output. Integers retain signed/unsigned kind
and their full 64-bit range. NIFKit's separate typed data profiles and their
UTF-8 rules are unchanged.

## Ownership and edits

`NifDocument` is an owning reference. Assigning it or a `NifNode` handle shares
the same document; it does not clone the tree. Handles remain valid when other
nodes are inserted, replaced, or removed. A handle also keeps its owning
document alive.

New nodes are detached. Use `document.add(node)` to attach a root, or
`parent.add(node)` to attach a child. `insert(index, node)` selects the position.
The same node cannot be attached twice. Use `remove(index)` or `node.detach()`
before moving it. Removal returns the detached handle. Indexed assignment
replaces a root or child and detaches the previous node. Self replacement is
a no-op. Tree edits cannot introduce a cycle.

```nim
let doc = parseNif("(first 1) (second)")
let moved = doc[0].remove(0)
doc[1].add moved
doc[0] = doc.newCompound("replacement")
```

`node.parent` returns `Option[NifNode]`; roots and detached nodes have no node
parent. Import `std/options` to inspect it with `isSome`, `isNone`, or `get`.
To attach a node from another document, use
`destination.cloneSubtree(sourceNode)`. It returns a detached deep copy, also
usable for independent duplication inside one document.

Detached nodes retain storage in their document. Releasing all references to
the document and its handles releases the arena. For long-lived editing
sessions, copy reachable roots into a fresh document to discard detached data:

```nim
let compacted = newNifDocument()
for root in doc:
  compacted.add compacted.cloneSubtree(root)
```

Scalar and line-information edits are allowed during traversal. Structural
changes during `walk` or root/child iteration raise a structured error when
iteration resumes. Collect handles first when a traversal should remove or
move nodes. Documents are mutable and are not internally synchronized; callers
must synchronize access when sharing them between threads.

## Source information and output

`hasLineInfo` reports whether a node has an explicit source-information suffix.
`lineInfo` returns its effective absolute position. Positions inherit from the
parent when no explicit suffix is present; comments do not inherit.
`node.lineInfo = value` sets an explicit absolute position and optional comment.
`clearLineInfo()` restores inheritance. Explicit positions are retained when a
subtree moves; inherited positions follow its new parent.

`renderNif` emits canonical NIF, preserving node kinds and representable suffix
metadata. Original whitespace, numeric bases, and escape spellings are not
retained. `renderBif` rebuilds pools, tag jumps, and global symbol indexes from
the reachable tree, so callers never repair token offsets after editing.
An unknown directive remains an ordinary compound node for the application to
inspect; the document API does not implement a dialect's semantics.

Some BIF values cannot be faithfully expressed in core NIF text: non-finite
IEEE-754 floats and an explicit empty filename beneath an inherited nonempty
filename. `renderBif` preserves these values. `renderNif` rejects them with a
structured error rather than silently changing their meaning.

## Markup export

Import `nifkit/markup` for `renderXml(document)` and `renderTsx(document)`.
`nifToXml` and `nifToTsx` accept NIF text, while `bifToXml` and `bifToTsx`
accept BIF bytes. All six APIs use the same markup mapping.

- A compound such as `(p "Hello " (em "world"))` supplies an element name and
  ordered children. Strings, identifiers and character atoms become text.
  Finite numbers become XML text or numeric JSX expressions.
- Leading `(kv (name) value)` nodes supply attributes. The name can also be
  an identifier or a string, as in `(kv "data-id" "example")`. A value can be
  a text or number atom or the boolean `(true)` or `(false)`. Keep attribute
  names unique within each element. Names keep their original spelling.
- Top-level `(.lang "html")`, `(.lang "xml")`, `(.lang "jsx")`, or
  `(.lang "tsx")` declares the markup language. For `niftools` exchange, put
  the declaration in its own node before the elements. Nimony's `nif2bif`
  consumes a leading `.lang` directive with its entire subtree.
  NIF version, index, vendor, platform, and configuration directives are
  consumed as metadata. XML requires one element root. TSX uses a JSX
  fragment for multiple element roots.
- XML accepts Unicode element and attribute names and the built-in `xml:`
  attribute prefix. TSX accepts ASCII JSX names, including custom-element
  names and member element names such as `(UI\2ECard)` for `<UI.Card />`.
  Define referenced components in the surrounding TSX file. TSX integers must
  fit JavaScript's safe integer range.

```nim
import nifkit/[document, markup]

let doc = parseNif("(article (h1 \"Welcome\"))")
doc[0][0][0].text = "Hello"
writeFile("article.xml", doc.renderXml())
writeFile("Article.tsx", "export default function Article() { return (" &
  doc.renderTsx() & "); }\n")
```

The exporters encode text and attributes for the target syntax. Invalid
markup produces a `NifKitError`. The consuming app selects its JSX runtime.
Tree rendering applies `maxOutputBytes`, `maxStringBytes`, and
`maxNestingDepth`. Conversion from source bytes also applies the limits of
the corresponding NIF or BIF parser.

### JavaScript imports in TSX

Use `nifToTsxModule`, `bifToTsxModule`, or `renderTsxModule` for a TSX module.
In the NIF tree, put import declarations first inside a `tsx` node.

```nif
(.nif27)
(.lang "tsx")
(tsx
  (import "react" (named Fragment))
  (import "./Button.js" (default Button))
  (Fragment (Button "Run")))
```

This emits `import { Fragment } from "react"` and
`import Button from "./Button.js"` before the default-exported component.
Use `(named Export Local)` for an aliased named import, `(namespace Name)`
for `import * as Name`, or `(import "./style.css")` for a side-effect import.
Use the NIF escape `\40` for `@` in a scoped specifier such as
`"\40scope/ui"`.
The consuming TypeScript build resolves the emitted module specifiers.

Use `(only Button Panel as Card)` to import multiple exports. In a `tsx`
module, a leading `(setup "...")` writes TypeScript into the component body
before the JSX return. An `(expr "...")` in a child or attribute writes a
JSX expression. Code uses standard NIF string escaping and follows the
TypeScript grammar of the consuming build.

### Top-level TSX code

Use `(module "…")` as the last child of `(tsx …)` to emit TypeScript or JSX
at the module's top level. Imports go before the single `module` string.
Component elements and `setup` belong to the component form of `tsx`.

```nif
(.nif27)
(.lang "tsx")
(tsx
  (import "./Counter.tsx" (default Counter))
  (module "export const example = <Counter />"))
```

This emits the import and `export const example = <Counter />` directly.
The module string uses ordinary NIF string escaping, so it survives NIF/BIF
exchange. A build tool can lower editing syntax such as code fences to that
string before parsing. The consuming TypeScript tool parses the code.

### TypeScript modules

Use a `ts` node for a plain TypeScript file. Its optional standalone
`(.lang "ts")` declaration matches the node. The `ts` node preserves the
module's kind through NIF/BIF exchange.

```nif
(.nif27)
(.lang "ts")
(ts
  (import "./arithmetic.ts" (only add))
  (module "export const answer: number = add\2820, 22\29"))
```

Use `nifToTsModule`, `bifToTsModule`, or `renderTsModule` to emit the imports
and the top-level code string. TypeScript modules consist of imports followed
by one `module` body. Use the `tsx` form for JSX.

### TSX project imports

`nifkit/tsx_project` provides `planTsxProject(projectRoot, entry)` for a
file-backed TypeScript or TSX module. It recognizes `(ts …)` and `(tsx …)`
bodies with optional matching standalone `.lang` headers.

```nif
(.nif27)
(.lang "tsx")
(tsx
  (output "src/views/Home.tsx")
  (import (nif "../components/Button.nif") (default Button))
  (import (nim "../logic.nim" (output "src/logic/save.js")) (only handleClick as save))
  (Button (kv onClick (expr "save"))))
```

Source references are relative to the template that declares them. Output
paths are relative to the generated Web project. The resolver reads the
imported NIF template's own `output` directive. Defaults place generated
files under `src/` using their project-relative source paths. The result
contains the rendered TypeScript and TSX by output path in the existing
`tsx` field, plus the Nim source/output pairs for the build driver. A caller
can pass a loader for editing syntax such as code fences lowered to ordinary
NIF strings. The default and explicit output extensions are `.ts` for `ts`
and `.tsx` for `tsx`. Imports between these outputs use the target extension.

Pass a top-level module as the project entry to resolve its NIF and Nim
imports and collect its dependencies. Default output names replace only
the final extension, so `Counter.test.nif` and `Counter.spec.nif` become
`Counter.test.tsx` and `Counter.spec.tsx`. Use an `output` directive to
choose a different destination.

### Nim logic in generated TSX

Put the implementation in `logic.nim`. `exportc` gives each procedure a
stable JavaScript name. The `emit` pragma exposes those names as ES module
exports. Use `cstring` for JavaScript strings at this interface.

```nim
proc label(name: cstring): cstring {.exportc.} =
  cstring("Hello, " & $name)

proc handleClick() {.exportc.} =
  echo "Clicked from Nim"

{.emit: "export { label, handleClick };".}
```

```sh
nim js -o:logic.mjs logic.nim
```

For TypeScript type checking, put the exported signatures in `logic.d.mts`
next to `logic.mjs`.

```ts
export function label(name: string): string;
export function handleClick(): void;
```

Generate `Page.tsx` alongside those files.

```nim
import nifkit/markup

let source = """(.nif27)
(.lang "tsx")
(tsx
  (import "./logic.mjs" (namespace nim))
  (button (kv onClick (.lang "nim" (ref handleClick)))
    (.lang "nim" (call label "nifkit"))))"""
writeFile("Page.tsx", nifToTsxModule(source))
```

`ref` passes the exported function as a value, as required for `onClick`.
`call` evaluates the function when the component renders and inserts its
result. Calls accept scalar arguments, including strings, numbers, and
`(true)` or `(false)`. Put conditional logic, formatting, and other operations
inside the exported Nim procedures.

The markup exporter defines the meaning of the nested `.lang "nim"` nodes.
NIF and BIF carry them as a tree. A consumer needs the markup mapping to
interpret the bindings and generate TSX.

Import the compiled Nim module as `nim` to use those bindings. The module
exporters also accept an explicit `nimModule` argument for documents that
supply the module specifier through the API. The app builds `logic.mjs` and
compiles the generated TSX.

## Validation and resource limits

`parseNif`, `parseBifTree`, `renderNif`, `renderBif`, `validateNif`, and
`validateDocument` accept `CodecLimits`. Existing codec defaults and the C ABI
are unchanged: omitted limits impose no application-level policy. Choose fixed
limits at untrusted-input boundaries.

```nim
var limits = defaultCodecLimits()
limits.maxInputBytes = 1_048_576
limits.maxOutputBytes = 2_097_152
limits.maxNestingDepth = 128
limits.maxTokens = 100_000
limits.maxContainerItems = 10_000
limits.maxStringBytes = 65_536
limits.maxPoolEntries = 10_000
limits.maxPoolBytes = 1_048_576
limits.maxIndexEntries = 10_000

let bounded = parseNif("(record 1)", limits)
bounded.validateDocument(limits)
```

Parsing checks input, token, pool, string, container, index, and nesting budgets
where applicable. `maxContainerItems` bounds roots and each compound's children.
The tree depth counts compound ancestors including the compound itself; a
top-level atom has depth zero. Parsing produces no serialized output, so
`maxOutputBytes` is enforced on rendering, not on an intermediate conversion.
`validateNif` uses the same parser; `validateDocument` verifies BIF output and its
resource budget. The typed-profile field/reference budgets retain their
existing meanings and do not count arena handles.

Factories and edits operate on caller-provided in-memory values. Output
validation checks the resulting reachable tree against the selected limits.
Text parsing, BIF tree loading, traversal, cloning, and rendering use explicit
work stacks instead of recursive owning nodes. Errors remain recoverable
`NifKitError` instances derived from the existing `BifError` base.

## Compatibility

The document API is additive. Existing `nifToBif`, `bifToNif`, `parseBif`,
`validateBif`, typed serializers, and C entry points remain available with their
existing signatures. Existing core NIF/BIF documents and typed data profiles
remain readable. Downstream applications can adopt the new API independently;
they do not need a coordinated update merely because NIFKit is upgraded.
The editable API lives in its own opt-in module, so existing imports do not
acquire additional general-purpose node constructors and editing operations.

Low-level integrations can also use `parseNifTokens` and `renderBifDocument`
with `BifDocument`, avoiding intermediate binary serialization. These do not
replace the original `parseBif` or `encodeBifDocument` entry points.
