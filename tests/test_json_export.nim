import std/[json, unittest]
import ../src/nifkit
import ../src/nifkit/[document, json_export]

suite "NIF JSON export":
  test "emits standard JSON from NIF, BIF and editable documents":
    let source = r"""(.nif27)
(.lang "json")
(oconstr
  (kv "compilerOptions" (oconstr (kv strict (true)) (kv jsx "react-jsx")))
  (kv "data" (aconstr "a\22\5C\0A" -1 4u 1.25 (false) (null))))"""
    let json = nifToJson(source)
    check json.parseJson() == %*{"compilerOptions": {"strict": true, "jsx": "react-jsx"},
                                "data": ["a\"\\\n", -1, 4, 1.25, false, nil]}
    check bifToJson(nifToBif(source)) == json
    check parseNif(source).renderJson() == json
    check nifToJson("(.lang \"json\" (aconstr))") == "[]"

  test "rejects invalid JSON dialect shapes and observes output limits":
    for source in ["", "1 2", "(true 1)", "(oconstr (kv key 1) (kv key 2))",
                   "(oconstr (kv 1 2))", "(invalid)", "(.lang \"html\") (aconstr)"]:
      expect NifKitError: discard nifToJson(source)
    let doc = parseNif("(aconstr (aconstr \"x\"))")
    var limits = defaultCodecLimits()
    limits.maxNestingDepth = 1
    expect NifKitError: discard doc.renderJson(limits)
    limits = defaultCodecLimits()
    limits.maxOutputBytes = 6
    expect NifKitError: discard doc.renderJson(limits)
