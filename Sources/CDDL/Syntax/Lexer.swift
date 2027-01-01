// The lexer of design §5.1. It reads the grammar's terminals (RFC 9682 Appendix A) greedily, as the PEG reading of
// RFC 8610 Appendix A does, decodes literals, and keeps byte offsets.

/// One token.
struct Token: Sendable {
  var kind: TokenKind
  /// Index into ``AST/sources``.
  var source: Int32
  /// UTF-8 offsets in the source.
  var start: Int32
  var end: Int32
  /// Whether `S` (a space, line break or comment), or the start of a source, comes right before the token.
  /// `genericparm`, `genericarg` and the tag forms allow no `S` before their `<` or `(`.
  var spaced: Bool
}

enum TokenKind: Equatable, Sendable {
  /// `id`: an index into ``AST/names``.
  case name(Int32)
  /// `ctlop`: the name after the dot.
  case control(Int32)
  /// `int`. `beforeStar` is whether it is a `uint` with `*` right after it: the two are one `occur` where a grpent
  /// starts (`[1*2 int]`), and a type and the next entry's occurrence elsewhere (`[x: 1*2 int]`).
  case integer(IntegerLiteral, beforeStar: Bool)
  case float(bitPattern: UInt64)
  /// An index into ``AST/strings``.
  case text(Int32)
  /// An index into ``AST/strings``.
  case bytes(Int32)
  /// `occur`: `"*" [uint]`, `?` or `+`. The `uint` before a `*` is an `integer` token.
  case occurrence(OccurrenceIndicator)
  /// `#`, `#N`, `#N.n`, or `#6.` and `#7.` before a `<`, which `number` then is `.type`.
  case hash(major: UInt8?, number: HeadNumber)
  case punctuation(Punctuation)
  /// After the last source.
  case end
}

enum Punctuation: Equatable, Sendable {
  case equals, slashEquals, doubleSlashEquals, slash, doubleSlash, arrow, caret, colon, comma
  case openParenthesis, closeParenthesis, openBrace, closeBrace, openBracket, closeBracket, less, greater
  case tilde, ampersand, inclusiveRange, exclusiveRange
}

/// Reads sources into tokens, and the names, strings and sources of the ``AST`` the parser then fills in.
struct Lexer {
  var ast = AST()
  var tokens: [Token] = []
  private var nameIDs: [String: Int32] = [:]
  private var stringIDs: [[UInt8]: Int32] = [:]
  private var bytes: [UInt8] = []
  private var source: Int32 = 0
  private var position = 0

  /// Appends the tokens of `text`.
  mutating func lex(_ text: CDDLSource) throws(CDDLSchemaError) {
    bytes = Array(text.text.utf8)
    source = Int32(ast.sources.count)
    position = 0
    ast.sources.append(SourceText(name: text.name, utf8: bytes, lineStarts: [0]))
    // Offsets are Int32 (design §5.3); no real schema comes near 2 GiB.
    guard bytes.count < Int32.max - 1 else {
      let span = ast.span(source: source, offsets: 0..<0)
      throw CDDLSchemaError(diagnostics: [
        CDDLDiagnostic(code: .limitExceeded, message: "A source of 2 GiB or more cannot be read", span: span)
      ])
    }
    var spaced = true
    while position < bytes.count {
      switch bytes[position] {
      case 0x20:
        position += 1
      case 0x0A:
        newline()
      case 0x0D where peek(1) == 0x0A:
        position += 1
        newline()
      case UInt8(ascii: ";"):
        try comment()
      default:
        let start = position
        let kind = try token()
        tokens.append(Token(kind: kind, source: source, start: Int32(start), end: Int32(position), spaced: spaced))
        spaced = false
        continue
      }
      spaced = true
    }
  }

  /// Appends the ``TokenKind/end`` token.
  mutating func finish() {
    let offset = Int32(ast.sources.last?.utf8.count ?? 0)
    tokens.append(Token(kind: .end, source: max(0, source), start: offset, end: offset, spaced: true))
  }

  // MARK: Tokens

  private mutating func token() throws(CDDLSchemaError) -> TokenKind {
    let byte = bytes[position]
    switch byte {
    case UInt8(ascii: "\""):
      return .text(try text())
    case UInt8(ascii: "'"):
      return .bytes(try byteString(start: position, base: nil))
    case UInt8(ascii: "-"), UInt8(ascii: "0")...UInt8(ascii: "9"):
      return try number()
    case UInt8(ascii: "#"):
      return try hash()
    case UInt8(ascii: "."):
      if peek(1) == UInt8(ascii: ".") {
        let exclusive = peek(2) == UInt8(ascii: ".")
        position += exclusive ? 3 : 2
        return .punctuation(exclusive ? .exclusiveRange : .inclusiveRange)
      }
      guard isEALPHA(peek(1)) else { throw unexpectedCharacter() }
      position += 1
      return .control(intern(id()))
    case UInt8(ascii: "*"):
      position += 1
      return .occurrence(OccurrenceIndicator(min: 0, max: isDigit(peek(0)) ? try uint() : nil))
    case UInt8(ascii: "?"):
      position += 1
      return .occurrence(OccurrenceIndicator(min: 0, max: 1))
    case UInt8(ascii: "+"):
      position += 1
      return .occurrence(OccurrenceIndicator(min: 1, max: nil))
    case UInt8(ascii: "="):
      return punctuation(peek(1) == UInt8(ascii: ">") ? (.arrow, 2) : (.equals, 1))
    case UInt8(ascii: "/"):
      if peek(1) == UInt8(ascii: "/") {
        return punctuation(peek(2) == UInt8(ascii: "=") ? (.doubleSlashEquals, 3) : (.doubleSlash, 2))
      }
      return punctuation(peek(1) == UInt8(ascii: "=") ? (.slashEquals, 2) : (.slash, 1))
    case UInt8(ascii: "^"): return punctuation((.caret, 1))
    case UInt8(ascii: ":"): return punctuation((.colon, 1))
    case UInt8(ascii: ","): return punctuation((.comma, 1))
    case UInt8(ascii: "("): return punctuation((.openParenthesis, 1))
    case UInt8(ascii: ")"): return punctuation((.closeParenthesis, 1))
    case UInt8(ascii: "{"): return punctuation((.openBrace, 1))
    case UInt8(ascii: "}"): return punctuation((.closeBrace, 1))
    case UInt8(ascii: "["): return punctuation((.openBracket, 1))
    case UInt8(ascii: "]"): return punctuation((.closeBracket, 1))
    case UInt8(ascii: "<"): return punctuation((.less, 1))
    case UInt8(ascii: ">"): return punctuation((.greater, 1))
    case UInt8(ascii: "~"): return punctuation((.tilde, 1))
    case UInt8(ascii: "&"): return punctuation((.ampersand, 1))
    default:
      guard isEALPHA(byte) else { throw unexpectedCharacter() }
      // `value` comes before `typename` in `type2`, so `h'` and `b64'` start byte strings (bsqual is case-insensitive).
      if byte | 0x20 == UInt8(ascii: "h"), peek(1) == UInt8(ascii: "'") {
        position += 1
        return .bytes(try byteString(start: position - 1, base: 16))
      }
      if byte | 0x20 == UInt8(ascii: "b"), peek(1) == UInt8(ascii: "6"), peek(2) == UInt8(ascii: "4"), peek(3) == UInt8(ascii: "'") {
        position += 3
        return .bytes(try byteString(start: position - 3, base: 64))
      }
      return .name(intern(id()))
    }
  }

  private mutating func punctuation(_ token: (Punctuation, length: Int)) -> TokenKind {
    position += token.length
    return .punctuation(token.0)
  }

  /// `id = EALPHA *(*("-" / ".") (EALPHA / DIGIT))`, greedily: `min..max` and `a.size` are one name each.
  private mutating func id() -> String {
    let start = position
    position += 1
    while true {
      var end = position
      while end < bytes.count, bytes[end] == UInt8(ascii: "-") || bytes[end] == UInt8(ascii: ".") { end += 1 }
      guard end < bytes.count, isEALPHA(bytes[end]) || isDigit(bytes[end]) else { break }
      position = end + 1
    }
    return String(decoding: bytes[start..<position], as: UTF8.self)
  }

  /// `#`, `#DIGIT`, `#DIGIT "." uint`, or `#6.`/`#7.` before `<`. A dot that starts none of these is left for the
  /// next token, as the PEG leaves it: `#0.x` is `#0` and `.x`.
  private mutating func hash() throws(CDDLSchemaError) -> TokenKind {
    position += 1
    guard isDigit(peek(0)) else { return .hash(major: nil, number: .none) }
    let major = bytes[position] - UInt8(ascii: "0")
    position += 1
    guard peek(0) == UInt8(ascii: ".") else { return .hash(major: major, number: .none) }
    if isDigit(peek(1)) {
      position += 1
      return .hash(major: major, number: .value(try uint()))
    }
    if peek(1) == UInt8(ascii: "<"), major == 6 || major == 7 {
      position += 1
      return .hash(major: major, number: .type)
    }
    return .hash(major: major, number: .none)
  }

  // MARK: Numbers

  /// `number`: `hexfloat / (int ["." fraction] ["e" exponent])`. An optional part that is not complete is not taken,
  /// so `1.e3` is `1` and `.e3`, and `[0x]` is `0` and `x` (design §5.1).
  private mutating func number() throws(CDDLSchemaError) -> TokenKind {
    let start = position
    let negative = bytes[position] == UInt8(ascii: "-")
    if negative {
      position += 1
      guard isDigit(peek(0)) else {
        position = start
        throw unexpectedCharacter()
      }
    }
    let radix = self.radix()
    let magnitude = digits(radix: radix)
    if radix == 16 {
      var end = position
      if peek(0) == UInt8(ascii: "."), isHexDigit(peek(1)) {
        end += 1
        while end < bytes.count, isHexDigit(bytes[end]) { end += 1 }
      }
      if end < bytes.count, bytes[end] | 0x20 == UInt8(ascii: "p"), let exponentEnd = exponent(at: end + 1) {
        position = exponentEnd
        return .float(bitPattern: try float(from: start))
      }
    }
    var isFloat = false
    if peek(0) == UInt8(ascii: "."), isDigit(peek(1)) {
      position += 1
      while isDigit(peek(0)) { position += 1 }
      isFloat = true
    }
    if position < bytes.count, bytes[position] | 0x20 == UInt8(ascii: "e"), let exponentEnd = exponent(at: position + 1) {
      position = exponentEnd
      isFloat = true
    }
    if isFloat {
      guard radix == 10 else {
        throw syntax(
          start..<position,
          "\(string(start..<position)) has no value: a fraction or exponent needs a decimal integer part; a hexadecimal float is written like 0x1.8p4 (RFC 9682 Appendix A, hexfloat)"
        )
      }
      return .float(bitPattern: try float(from: start))
    }
    let value: IntegerLiteral
    if magnitude.high == 0, !negative || magnitude.low == 0 {
      value = .unsigned(magnitude.low)
    } else if negative, magnitude.high == 0 {
      value = .negative(magnitude.low - 1)
    } else if negative, magnitude.high == 1, magnitude.low == 0 {
      value = .negative(.max)
    } else {
      value = .outOfRange
    }
    return .integer(value, beforeStar: !negative && peek(0) == UInt8(ascii: "*"))
  }

  /// The radix of the `uint` at `position`, past its `0x` or `0b`: `0x` and `0b` need a digit after them, or the
  /// `uint` is `"0"` (RFC 9682 Appendix A). Case-insensitive, as ABNF strings are (DT-01).
  private mutating func radix() -> UInt64 {
    guard bytes[position] == UInt8(ascii: "0"), position + 2 < bytes.count else { return 10 }
    switch bytes[position + 1] | 0x20 {
    case UInt8(ascii: "x") where isHexDigit(bytes[position + 2]):
      position += 2
      return 16
    case UInt8(ascii: "b") where bytes[position + 2] == UInt8(ascii: "0") || bytes[position + 2] == UInt8(ascii: "1"):
      position += 2
      return 2
    default:
      return 10
    }
  }

  /// The digits of a `uint` in `radix`, which ``radix()`` just read, as high × 2^64 + low, with `high` stopping at 2.
  /// A decimal `0` is one digit: `01` is `0` then `1`.
  private mutating func digits(radix: UInt64) -> (high: UInt64, low: UInt64) {
    if radix == 10, bytes[position] == UInt8(ascii: "0") {
      position += 1
      return (0, 0)
    }
    var high: UInt64 = 0
    var low: UInt64 = 0
    while let digit = hexValue(peek(0)), UInt64(digit) < radix {
      position += 1
      let (carry, product) = low.multipliedFullWidth(by: radix)
      let (sum, overflow) = product.addingReportingOverflow(UInt64(digit))
      low = sum
      high = min(2, high * radix + carry + (overflow ? 1 : 0))
    }
    return (high, low)
  }

  /// `["+" / "-"] 1*DIGIT` at `offset`: where it ends, or `nil` when there is none.
  private func exponent(at offset: Int) -> Int? {
    var end = offset
    if end < bytes.count, bytes[end] == UInt8(ascii: "+") || bytes[end] == UInt8(ascii: "-") { end += 1 }
    guard end < bytes.count, isDigit(bytes[end]) else { return nil }
    while end < bytes.count, isDigit(bytes[end]) { end += 1 }
    return end
  }

  /// The float from `start` to `position`, rounded by `Double(String)`, which reads hexfloats too once `0X` and `P`
  /// are lowercase (design §5.1). Overflow gives ±∞ (DT-11).
  private func float(from start: Int) throws(CDDLSchemaError) -> UInt64 {
    // Double(String) gives nil beyond 16 384 bytes, so longer literals are unsupported, on every platform alike. If a
    // schema ever needs one, keep ~800 significant digits and a sticky digit, and move the rest into the exponent.
    guard position - start <= 16_384, let value = Double(string(start..<position).lowercased()) else {
      throw CDDLSchemaError(diagnostics: [
        CDDLDiagnostic(
          code: .unsupported,
          message: "A float literal of more than 16 384 bytes is more than this version can round",
          span: ast.span(source: source, offsets: Int32(start)..<Int32(position))
        )
      ])
    }
    return value.bitPattern
  }

  /// The `uint` at `position`, which starts with a digit: an occurrence's upper bound or the number of `#N.n`, which
  /// beyond 64 bits is unsupported in 0.1 (design §5.1).
  private mutating func uint() throws(CDDLSchemaError) -> UInt64 {
    let start = position
    let magnitude = digits(radix: radix())
    guard magnitude.high == 0 else {
      throw CDDLSchemaError(diagnostics: [
        CDDLDiagnostic(
          code: .unsupported,
          message: "\(string(start..<position)) does not fit in 64 bits, which this version needs here",
          span: ast.span(source: source, offsets: Int32(start)..<Int32(position))
        )
      ])
    }
    return magnitude.low
  }

  // MARK: Strings

  /// `text = %x22 *SCHAR %x22`, with its escapes decoded.
  private mutating func text() throws(CDDLSchemaError) -> Int32 {
    let start = position
    position += 1
    var value: [UInt8] = []
    while true {
      guard position < bytes.count else { throw syntax(start..<position, "This text string has no closing quote") }
      switch bytes[position] {
      case UInt8(ascii: "\""):
        position += 1
        return intern(value)
      case UInt8(ascii: "\\"):
        try escape(into: &value, inBytes: false)
      case 0x0A, 0x0D:
        throw syntax(position..<position + 1, "A text string cannot hold a line break; write \\n (RFC 9682 Appendix A, SCHAR)")
      default:
        let length = try characterLength()
        value.append(contentsOf: bytes[position..<position + length])
        position += length
      }
    }
  }

  /// `bytes = [bsqual] %x27 *BCHAR %x27`, then for `h` (`base` 16) and `b64` (64) the second stage of RFC 9682
  /// Appendix B.2. A line break in the literal is LF, whether the source has LF or CRLF (design §5.1, DT-10).
  private mutating func byteString(start: Int, base: Int?) throws(CDDLSchemaError) -> Int32 {
    position += 1
    var value: [UInt8] = []
    while true {
      guard position < bytes.count else { throw syntax(start..<position, "This byte string has no closing quote") }
      switch bytes[position] {
      case UInt8(ascii: "'"):
        position += 1
        switch base {
        case 16: return intern(try decodeHex(value, literal: start))
        case 64: return intern(try decodeBase64(value, literal: start))
        default: return intern(value)
        }
      case UInt8(ascii: "\\"):
        try escape(into: &value, inBytes: true)
      case 0x0A:
        value.append(0x0A)
        newline()
      case 0x0D where peek(1) == 0x0A:
        value.append(0x0A)
        position += 1
        newline()
      default:
        let length = try characterLength()
        value.append(contentsOf: bytes[position..<position + length])
        position += length
      }
    }
  }

  /// `SESC`, and `"\'"` in byte strings (RFC 9682 §2.1.1). Any other escape is a syntax error (DT-06).
  private mutating func escape(into value: inout [UInt8], inBytes: Bool) throws(CDDLSchemaError) {
    let start = position
    position += 1
    guard position < bytes.count else { throw syntax(start..<position, "A backslash ends the source") }
    let byte = bytes[position]
    position += 1
    switch byte {
    case UInt8(ascii: "\""), UInt8(ascii: "/"), UInt8(ascii: "\\"): value.append(byte)
    case UInt8(ascii: "b"): value.append(0x08)
    case UInt8(ascii: "f"): value.append(0x0C)
    case UInt8(ascii: "n"): value.append(0x0A)
    case UInt8(ascii: "r"): value.append(0x0D)
    case UInt8(ascii: "t"): value.append(0x09)
    case UInt8(ascii: "'") where inBytes: value.append(byte)
    case UInt8(ascii: "u"):
      let scalar = try hexchar(escape: start)
      Unicode.UTF8.encode(Unicode.Scalar(scalar)!) { value.append($0) }
    default:
      if byte >= 0x80 { position += Lexer.scalar(in: bytes, at: position - 1).length - 1 }
      throw syntax(
        start..<position,
        "\(string(start..<position)) is not an escape; \(inBytes ? "byte strings allow \\' and" : "text strings allow") \\\" \\/ \\\\ \\b \\f \\n \\r \\t \\uXXXX \\u{…} (RFC 9682 §2.1.1)"
      )
    }
  }

  /// `hexchar`: `{…}` with a scalar value in it, four hex digits of one, or a surrogate pair, which stands for one
  /// scalar value.
  private mutating func hexchar(escape start: Int) throws(CDDLSchemaError) -> UInt32 {
    func invalid(_ reason: String) -> CDDLSchemaError {
      syntax(start..<position, "\(string(start..<position)) is not a \\u escape: \(reason) (RFC 9682 §2.1.1, hexchar)")
    }
    if peek(0) == UInt8(ascii: "{") {
      position += 1
      var value: UInt32 = 0
      var digits = 0
      var significant = 0
      while let digit = hexValue(peek(0)) {
        position += 1
        digits += 1
        if value != 0 || digit != 0 { significant += 1 }
        if significant <= 6 { value = value << 4 | digit }
      }
      guard peek(0) == UInt8(ascii: "}") else { throw invalid("the hex digits need a closing }") }
      position += 1
      guard digits > 0 else { throw invalid("there are no hex digits") }
      guard significant <= 6, value <= 0x10FFFF else { throw invalid("beyond U+10FFFF") }
      guard !(0xD800...0xDFFF).contains(value) else { throw invalid("a surrogate code point is not a scalar value") }
      return value
    }
    guard let unit = fourHexDigits() else { throw invalid("it needs four hex digits or {…}") }
    switch unit {
    case 0xDC00...0xDFFF:
      throw invalid("a low surrogate needs a high surrogate before it")
    case 0xD800...0xDBFF:
      guard peek(0) == UInt8(ascii: "\\"), peek(1) == UInt8(ascii: "u") else {
        throw invalid("a high surrogate needs \\u and a low surrogate after it")
      }
      position += 2
      guard let low = fourHexDigits(), (0xDC00...0xDFFF).contains(low) else {
        throw invalid("a high surrogate needs a low surrogate after it")
      }
      return 0x10000 + (unit - 0xD800) << 10 + (low - 0xDC00)
    default:
      return unit
    }
  }

  private mutating func fourHexDigits() -> UInt32? {
    var value: UInt32 = 0
    for _ in 0..<4 {
      guard let digit = hexValue(peek(0)) else { return nil }
      value = value << 4 | digit
      position += 1
    }
    return value
  }

  /// `h'…'` after its escapes: hex digits, two to a byte, with `S` anywhere (DT-08).
  private func decodeHex(_ content: [UInt8], literal start: Int) throws(CDDLSchemaError) -> [UInt8] {
    let digits = try withoutSpace(content, literal: start)
    let values = digits.compactMap(hexValue)
    guard values.count == digits.count else {
      throw syntax(start..<position, "An h'' literal holds only hex digits, spaces, line breaks and comments")
    }
    guard values.count % 2 == 0 else {
      throw syntax(start..<position, "An h'' literal needs an even number of hex digits (RFC 8610 §3.1)")
    }
    return stride(from: 0, to: values.count, by: 2).map { UInt8(values[$0] << 4 | values[$0 + 1]) }
  }

  /// `b64'…'` after its escapes: either alphabet, padding optional, pad bits not checked (RFC 9741 §2.1, DT-09).
  private func decodeBase64(_ content: [UInt8], literal start: Int) throws(CDDLSchemaError) -> [UInt8] {
    var characters = try withoutSpace(content, literal: start)
    var padding = 0
    while characters.last == UInt8(ascii: "=") {
      characters.removeLast()
      padding += 1
    }
    var values: [UInt32] = []
    for character in characters {
      let value: UInt32
      switch character {
      case UInt8(ascii: "A")...UInt8(ascii: "Z"): value = UInt32(character - UInt8(ascii: "A"))
      case UInt8(ascii: "a")...UInt8(ascii: "z"): value = UInt32(character - UInt8(ascii: "a")) + 26
      case UInt8(ascii: "0")...UInt8(ascii: "9"): value = UInt32(character - UInt8(ascii: "0")) + 52
      case UInt8(ascii: "+"), UInt8(ascii: "-"): value = 62
      case UInt8(ascii: "/"), UInt8(ascii: "_"): value = 63
      default:
        throw syntax(start..<position, "A b64'' literal holds only base64 or base64url characters, with = padding at the end")
      }
      values.append(value)
    }
    // `=` only completes the last group: one after three characters, two after two (RFC 4648 §4).
    guard values.count % 4 != 1, padding == 0 || (values.count % 4 >= 2 && values.count % 4 + padding == 4) else {
      throw syntax(start..<position, "A b64'' literal has \(values.count) characters and \(padding) padding, which is no whole number of bytes")
    }
    var result: [UInt8] = []
    var group = 0
    while group < values.count {
      let chunk = values[group..<min(group + 4, values.count)]
      let bits = chunk.enumerated().reduce(UInt32(0)) { $0 | $1.element << (18 - 6 * UInt32($1.offset)) }
      for index in 0..<chunk.count - 1 { result.append(UInt8(truncatingIfNeeded: bits >> (16 - 8 * UInt32(index)))) }
      group += 4
    }
    return result
  }

  /// The content of an `h''` or `b64''` literal without `S`: spaces, line breaks and `;` comments, which may end at
  /// the end of the content (RFC 9682 Appendix B.2; DT-04).
  private func withoutSpace(_ content: [UInt8], literal start: Int) throws(CDDLSchemaError) -> [UInt8] {
    var result: [UInt8] = []
    var index = 0
    while index < content.count {
      switch content[index] {
      case 0x20, 0x0A:
        index += 1
      case 0x0D where index + 1 < content.count && content[index + 1] == 0x0A:
        index += 2
      case UInt8(ascii: ";"):
        index += 1
        while index < content.count, content[index] != 0x0A, content[index] != 0x0D {
          let (scalar, length) = Lexer.scalar(in: content, at: index)
          guard Lexer.isPrintable(scalar) else {
            throw syntax(start..<position, "A comment in this literal holds U+\(hex(scalar)), which comments cannot hold (RFC 9682 Appendix A, PCHAR)")
          }
          index += length
        }
      default:
        result.append(content[index])
        index += 1
      }
    }
    return result
  }

  // MARK: Characters

  /// `COMMENT`, up to the LF or CRLF that ends it, or to the end of the source (DT-03).
  private mutating func comment() throws(CDDLSchemaError) {
    position += 1
    while position < bytes.count, bytes[position] != 0x0A, !(bytes[position] == 0x0D && peek(1) == 0x0A) {
      position += try characterLength()
    }
  }

  /// The length of the character at `position`, which must be printable ASCII or `NONASCII` (RFC 9682 Appendix A):
  /// not a tab, a CR without an LF, DEL or a C1 control (DT-10).
  private func characterLength() throws(CDDLSchemaError) -> Int {
    let (scalar, length) = Lexer.scalar(in: bytes, at: position)
    guard Lexer.isPrintable(scalar) else { throw unexpectedCharacter() }
    return length
  }

  /// `%x20-7E / NONASCII`.
  private static func isPrintable(_ scalar: UInt32) -> Bool {
    (0x20...0x7E).contains(scalar) || (0xA0...0xD7FF).contains(scalar) || (0xE000...0x10FFFD).contains(scalar)
  }

  /// The scalar that starts at `index` of valid UTF-8, and its length.
  private static func scalar(in bytes: [UInt8], at index: Int) -> (value: UInt32, length: Int) {
    let lead = UInt32(bytes[index])
    let length = lead < 0x80 ? 1 : lead < 0xE0 ? 2 : lead < 0xF0 ? 3 : 4
    guard length > 1 else { return (lead, 1) }
    var value = lead & (0x7F >> UInt32(length))
    for offset in 1..<length { value = value << 6 | UInt32(bytes[index + offset] & 0x3F) }
    return (value, length)
  }

  private func unexpectedCharacter() -> CDDLSchemaError {
    let (scalar, length) = Lexer.scalar(in: bytes, at: position)
    let message: String
    switch scalar {
    case 0x09:
      message = "A tab is not allowed in CDDL; use spaces (RFC 9682 Appendix A)"
    case 0x0D:
      message = "A carriage return is allowed only before a line feed (RFC 9682 Appendix A, CRLF)"
    case 0xFEFF where position == 0:
      message = "The source starts with a byte order mark (U+FEFF); save it as UTF-8 without one"
    case 0...0x1F, 0x7F...0x9F:
      message = "The control character U+\(hex(scalar)) is not allowed in CDDL (RFC 9682 Appendix A, NONASCII)"
    case 0x10FFFE...:
      message = "U+\(hex(scalar)) is not allowed in CDDL (RFC 9682 Appendix A, NONASCII)"
    case 0x21...0x7E:
      message = "\(Character(Unicode.Scalar(scalar)!)) cannot start any CDDL syntax here"
    default:
      message = "U+\(hex(scalar)) is allowed only in strings and comments (RFC 9682 Appendix A)"
    }
    return syntax(position..<position + length, message)
  }

  // MARK: Helpers

  private mutating func newline() {
    position += 1
    ast.sources[Int(source)].lineStarts.append(Int32(position))
  }

  private func peek(_ offset: Int) -> UInt8? {
    position + offset < bytes.count ? bytes[position + offset] : nil
  }

  private func string(_ range: Range<Int>) -> String {
    String(decoding: bytes[range], as: UTF8.self)
  }

  private func syntax(_ range: Range<Int>, _ message: String) -> CDDLSchemaError {
    let span = ast.span(source: source, offsets: Int32(range.lowerBound)..<Int32(range.upperBound))
    return CDDLSchemaError(diagnostics: [CDDLDiagnostic(code: .syntax, message: message, span: span)])
  }

  private mutating func intern(_ name: String) -> Int32 {
    if let id = nameIDs[name] { return id }
    let id = Int32(ast.names.count)
    ast.names.append(name)
    nameIDs[name] = id
    return id
  }

  private mutating func intern(_ string: [UInt8]) -> Int32 {
    if let id = stringIDs[string] { return id }
    let id = Int32(ast.strings.count)
    ast.strings.append(string)
    stringIDs[string] = id
    return id
  }
}

private func isDigit(_ byte: UInt8?) -> Bool {
  guard let byte else { return false }
  return (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(byte)
}

private func isHexDigit(_ byte: UInt8?) -> Bool {
  hexValue(byte) != nil
}

private func hexValue(_ byte: UInt8?) -> UInt32? {
  guard let byte else { return nil }
  switch byte {
  case UInt8(ascii: "0")...UInt8(ascii: "9"): return UInt32(byte - UInt8(ascii: "0"))
  case UInt8(ascii: "a")...UInt8(ascii: "f"): return UInt32(byte - UInt8(ascii: "a")) + 10
  case UInt8(ascii: "A")...UInt8(ascii: "F"): return UInt32(byte - UInt8(ascii: "A")) + 10
  default: return nil
  }
}

/// `EALPHA = ALPHA / "@" / "_" / "$"`.
private func isEALPHA(_ byte: UInt8?) -> Bool {
  guard let byte else { return false }
  switch byte {
  case UInt8(ascii: "A")...UInt8(ascii: "Z"), UInt8(ascii: "a")...UInt8(ascii: "z"), UInt8(ascii: "@"), UInt8(ascii: "_"),
    UInt8(ascii: "$"):
    return true
  default:
    return false
  }
}

private func hex(_ scalar: UInt32) -> String {
  let digits = String(scalar, radix: 16, uppercase: true)
  return String(repeating: "0", count: max(0, 4 - digits.count)) + digits
}
