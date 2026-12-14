## UTF-8 validation and string escaping shared by JSON and JavaScript output.
import std/[strutils, unicode]
import ../codec_limits

iterator utf8Chars*(value: string): tuple[code: int, first, pastLast: int] =
  if validateUtf8(value) >= 0:
    raiseCodecError(nkeInvalidUtf8, "output requires valid UTF-8")
  var index = 0
  while index < value.len:
    let start = index
    var rune: Rune
    fastRuneAt(value, index, rune, true)
    let code = int(rune)
    if code > 0x10FFFF or code in 0xD800 .. 0xDFFF or
        (index - start == 3 and code < 0x800) or
        (index - start == 4 and code < 0x10000):
      raiseCodecError(nkeInvalidUtf8, "output requires valid UTF-8")
    yield (code, start, index)

proc appendQuotedString*(output: var string; value: string; limits: CodecLimits) =
  template add(part: string | char) = output.boundedAdd(part, limits)
  add '"'
  for code, first, pastLast in utf8Chars(value):
    case code
    of 0x22: add "\\\""
    of 0x5C: add "\\\\"
    of 0x09: add "\\t"
    of 0x0A: add "\\n"
    of 0x0D: add "\\r"
    of 0x00..0x08, 0x0B..0x0C, 0x0E..0x1F, 0x2028, 0x2029:
      add "\\u" & toHex(code, 4)
    else:
      for index in first ..< pastLast: add value[index]
  add '"'
