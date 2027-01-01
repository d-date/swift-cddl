import Testing

@testable import CDDL

/// The literals of RFC 9682 Appendix A: numbers (RFC 8610 §3.1, App. G.5), text strings (RFC 9682 §2.1.1) and byte
/// strings in two stages (RFC 9682 App. B.2), with DT-01, DT-04, DT-06 to DT-12. Values are written as
/// ``dump(_:_:)`` renders them: text with `\xNN` for bytes outside printable ASCII, bytes always as `h'…'`.
@Suite struct RFC9682LiteralTests {
  /// The value `literal` parses to, or the diagnostic's message.
  static func value(_ literal: String) -> String {
    let tree = dumpCDDL("a = " + literal)
    return tree.hasPrefix("type a = ") ? String(tree.dropFirst(9)) : tree
  }

  // MARK: Numbers

  static let numbers: [(String, String)] = [
    /// uint = "0".
    ("0", "0"),
    /// uint = DIGIT1 *DIGIT.
    ("1234", "1234"),
    /// uint = "0x" 1*HEXDIG, either case, and "0X" (DT-01).
    ("0x1F", "31"), ("0X1f", "31"),
    /// uint = "0b" 1*BINDIG, and "0B" (DT-01).
    ("0b101", "5"), ("0B101", "5"),
    /// int = ["-"] uint.
    ("-1", "-1"), ("-0x10", "-16"), ("-0b1", "-1"),
    /// int: `-0` is the integer 0 (DT-11).
    ("-0", "0"),
    /// int: the CBOR integers are 0…2^64−1 and −2^64…−1 (RFC 8949 §3.1).
    ("18446744073709551615", "18446744073709551615"), ("0xFFFFFFFFFFFFFFFF", "18446744073709551615"),
    ("-18446744073709551616", "-18446744073709551616"), ("-0x10000000000000000", "-18446744073709551616"),
    /// int: beyond them is valid syntax, which lowering reports as unsupported in 0.1 (DT-12).
    ("18446744073709551616", "outOfRange"), ("-18446744073709551617", "outOfRange"),
    ("0b1" + String(repeating: "0", count: 64), "outOfRange"), ("99999999999999999999999999999999999999", "outOfRange"),
    /// As above, as a range bound (DT-12).
    ("0..18446744073709551616", "(0 .. outOfRange)"),
    /// number = int ["." fraction] ["e" exponent].
    ("1.5", "1.5"), ("-2.25", "-2.25"), ("1e3", "1000.0"), ("1.5e-3", "0.0015"), ("1e+3", "1000.0"),
    /// exponent: "e" is case-insensitive (DT-01).
    ("1E3", "1000.0"),
    /// number: rounded to the nearest binary64 (DT-11).
    ("0.1", "0.1"), ("1e-400", "0.0"),
    /// number: overflow is ±∞ (DT-11).
    ("1e400", "inf"), ("-1e400", "-inf"),
    /// number: `-0.0` is the float −0.0.
    ("-0.0", "-0.0"),
    /// hexfloat = ["-"] "0x" 1*HEXDIG ["." 1*HEXDIG] "p" exponent (RFC 8610 App. G.5: 0x1.8p0 = 0x18p-4 = 1.5).
    ("0x1.8p0", "1.5"), ("0x18p-4", "1.5"), ("-0x1p3", "-8.0"), ("0x1p-1074", "5e-324"),
    /// hexfloat: "0X" and "P" (DT-01).
    ("0X1.8P0", "1.5"),
    /// hexfloat: beyond binary64 is ∞ (DT-11).
    ("0x1p1024", "inf"),
    /// number: an incomplete optional part is not taken, as the PEG does not take it.
    ("[1.5e, 0x1p, 1.e3 2]", "[1.5, e, 1, p, (1 .e3 2)]"),
  ]

  @Test(arguments: numbers)
  func readsNumbers(literal: String, value: String) {
    #expect(Self.value(literal) == value)
  }

  @Test func floatsKeepTheirBits() throws {
    let ast = try parseCDDL("a = 0.1 b = -0.0 c = 0x1.fffffffffffffp1023")
    let bits = ast.rules.map { rule -> UInt64? in
      guard case .float(let bits) = ast.nodes[Int(ast.children(rule).last!)].kind else { return nil }
      return bits
    }
    #expect(bits == [Double(0.1).bitPattern, Double(-0.0).bitPattern, Double.greatestFiniteMagnitude.bitPattern])
  }

  /// `int ["." fraction] ["e" exponent]` allows a hexadecimal or binary int with a decimal fraction or an exponent,
  /// which has no value: a syntax error (design §5.1, DT-11).
  @Test(arguments: ["0x10.5", "0b1.1", "0b1e3", "0x1.8", "-0x1.8e3"])
  func rejectsNumbersWithoutAValue(literal: String) throws {
    let diagnostic = try #require(syntaxDiagnostic("a = " + literal))
    #expect(diagnostic.code == .syntax)
    #expect(diagnostic.span?.utf8Offsets == 4..<(4 + literal.utf8.count))
  }

  static let uintsBeyond64Bits: [(String, Range<Int>)] = [
    /// occur = [uint] "*" [uint]: the lower bound, without the "*".
    ("a = [18446744073709551616* int]", 5..<25),
    /// occur: the upper bound, decimal and hexadecimal.
    ("a = [*18446744073709551616 int]", 6..<26), ("a = [0*0x10000000000000000 int]", 7..<26),
    /// head-number = uint, of #6 and #7.
    ("a = #6.18446744073709551616(int)", 7..<27), ("a = #7.18446744073709551616", 7..<27),
    /// "#" DIGIT ["." uint].
    ("a = #0.18446744073709551616", 7..<27),
  ]

  /// An occurrence bound or the number of `#N.n` beyond 64 bits: unsupported in 0.1 (design §5.1). The span and the
  /// message hold the digits.
  @Test(arguments: uintsBeyond64Bits)
  func rejectsUIntsBeyond64BitsWhereTheyAreNoValue(source: String, offsets: Range<Int>) throws {
    let diagnostic = try #require(syntaxDiagnostic(source))
    #expect(diagnostic.code == .unsupported)
    #expect(diagnostic.span?.utf8Offsets == offsets)
    let digits = String(decoding: Array(source.utf8)[offsets], as: UTF8.self)
    #expect(diagnostic.message.hasPrefix(digits + " does not fit in 64 bits"), "\(diagnostic.message)")
  }

  /// number: `Double(String)` rounds at most 16 384 bytes, so a longer float is valid syntax this version does not
  /// round (DT-11).
  @Test func roundsFloatsOfUpTo16384Bytes() throws {
    #expect(Self.value("1." + String(repeating: "9", count: 16382)) == "2.0")
    let diagnostic = try #require(syntaxDiagnostic("a = 1." + String(repeating: "9", count: 16383)))
    #expect(diagnostic.code == .unsupported)
    #expect(diagnostic.span?.utf8Offsets == 4..<16389)
  }

  // MARK: Text strings

  static let texts: [(String, String)] = [
    /// text = %x22 *SCHAR %x22.
    (#""""#, #""""#),
    /// SCHAR = %x20-21 / %x23-5B / %x5D-7E.
    (#"" !#[]~""#, #"" !#[]~""#),
    /// SCHAR = NONASCII, kept as UTF-8, U+FEFF included.
    ("\"é\u{FEFF}\u{10FFFD}\"", #""\xc3\xa9\xef\xbb\xbf\xf4\x8f\xbf\xbd""#),
    /// SESC = "\" %x22.
    (#""\"""#, #""\x22""#),
    /// SESC = "\" "/".
    (#""\/""#, #""/""#),
    /// SESC = "\" "\".
    (#""\\""#, #""\x5c""#),
    /// SESC = "\" %x62 / %x66 / %x6E / %x72 / %x74.
    (#""\b\f\n\r\t""#, #""\x08\x0c\x0a\x0d\x09""#),
    /// hexchar = non-surrogate, either case (RFC 9682 §2.1.1 note).
    (#""\u0041\u00e9\u00E9""#, #""A\xc3\xa9\xc3\xa9""#),
    /// hexchar = high-surrogate "\" %x75 low-surrogate: one scalar value.
    (#""\uD83C\uDC73\ud83c\udc73""#, #""\xf0\x9f\x81\xb3\xf0\x9f\x81\xb3""#),
    /// hexchar = "{" hexscalar "}".
    (#""\u{1F073}\u{e9}\u{10FFFF}""#, #""\xf0\x9f\x81\xb3\xc3\xa9\xf4\x8f\xbf\xbf""#),
    /// hexchar = "{" 1*"0" [hexscalar] "}": leading zeros, and U+0000.
    (#""\u{0}\u{00000041}""#, #""\x00A""#),
    /// SESC may give characters that cannot appear raw.
    (#""\u0085\u007F""#, #""\xc2\x85\x7f""#),
  ]

  @Test(arguments: texts)
  func readsTextStrings(literal: String, value: String) {
    #expect(Self.value(literal) == value)
  }

  static let invalidTexts: [(String, Range<Int>)] = [
    /// SESC: `\'` is for byte strings only (RFC 9682 §2.1.1, DT-06).
    (#""\'""#, 5..<7),
    /// SESC: the escapes RFC 8610 allowed and RFC 9682 dropped (DT-06).
    (#""x\ay""#, 6..<8), (#""\%""#, 5..<7), (#""\x41""#, 5..<7), ("\"\\é\"", 5..<8),
    /// SESC: %x75 is a lowercase u.
    (#""\U0041""#, 5..<7),
    /// hexchar: `{}` needs a digit.
    (#""\u{}""#, 5..<9),
    /// hexscalar: at most 10FFFF, and six significant digits.
    (#""\u{110000}""#, 5..<15), (#""\u{1000000}""#, 5..<16), (#""\u{0110000}""#, 5..<16),
    /// hexscalar excludes surrogates.
    (#""\u{D800}""#, 5..<13),
    /// hexchar: a high surrogate needs a low one after it, and a low one cannot stand alone.
    (#""\uD800""#, 5..<11), (#""\uD800\u0041""#, 5..<17), (#""\uDC73""#, 5..<11),
    /// hexchar: four digits.
    (#""\u12""#, 5..<9),
    /// hexchar: a closing brace.
    (#""\u{12""#, 5..<10),
    /// text: a closing quote.
    (#""abc"#, 4..<8),
    /// SCHAR has no line break, tab, DEL, C1 or U+10FFFE…10FFFF (RFC 9682 §2.1.2, DT-10).
    ("\"a\nb\"", 6..<7), ("\"a\tb\"", 6..<7), ("\"\u{7F}\"", 5..<6), ("\"\u{85}\"", 5..<7), ("\"\u{10FFFF}\"", 5..<9),
  ]

  @Test(arguments: invalidTexts)
  func rejectsTextStrings(literal: String, offsets: Range<Int>) throws {
    let diagnostic = try #require(syntaxDiagnostic("a = " + literal))
    #expect(diagnostic.code == .syntax)
    #expect(diagnostic.span?.utf8Offsets == offsets, "\(diagnostic.message)")
  }

  /// NONASCII = %xA0-D7FF / %xE000-10FFFD: U+10FFFE and U+10FFFF are allowed nowhere, in strings and comments
  /// neither.
  @Test(arguments: ["a = \"\u{10FFFE}\"", "a = '\u{10FFFF}'", "a = 1 ; \u{10FFFF}"])
  func namesTheScalarsNoStringHolds(source: String) throws {
    let diagnostic = try #require(syntaxDiagnostic(source))
    #expect(diagnostic.message.hasSuffix("is not allowed in CDDL (RFC 9682 Appendix A, NONASCII)"), "\(diagnostic.message)")
  }

  // MARK: RFC 9682 §2.2

  /// Figure 5: every rule gives the bytes of Figure 6, as text for a, b and c and as a byte string for x, y and z.
  static let figure5: [(String, String)] = [
    /// a: `\u{}` escapes of three characters.
    ("a", #""D\u{6f}mino's \u{1F073} + \u{2318}""#),
    /// b: JSON-like escapes.
    ("b", #""Domino's \uD83C\uDC73 + \u2318""#),
    /// c: unescaped.
    ("c", #""Domino's 🁳 + ⌘""#),
    /// x: in a byte string given as text, `'` is escaped, here as `\u{27}`.
    ("x", #"'D\u{6f}mino\u{27}s \u{1F073} + \u{2318}'"#),
    /// y: JSON-like escapes, and `\'`.
    ("y", #"'Domino\'s \uD83C\uDC73 + \u2318'"#),
    /// z: only `'` escaped.
    ("z", #"'Domino\'s 🁳 + ⌘'"#),
  ]

  @Test(arguments: figure5)
  func figure5GivesTheBytesOfFigure6(rule: String, literal: String) throws {
    let ast = try parseCDDL("start = [a, b, c, x, y, z]\n\(rule) = \(literal)")
    let value = ast.children(ast.rules[1]).last!
    let expected: [UInt8] = [
      0x44, 0x6f, 0x6d, 0x69, 0x6e, 0x6f, 0x27, 0x73, 0x20, 0xf0, 0x9f, 0x81, 0xb3, 0x20, 0x2b, 0x20, 0xe2, 0x8c, 0x98,
    ]
    switch ast.nodes[Int(value)].kind {
    case .text(let string): #expect(ast.strings[Int(string)] == expected && ["a", "b", "c"].contains(rule))
    case .bytes(let string): #expect(ast.strings[Int(string)] == expected && ["x", "y", "z"].contains(rule))
    default: Issue.record("\(rule) is \(ast.nodes[Int(value)].kind)")
    }
  }

  // MARK: Byte strings

  static let byteStrings: [(String, String)] = [
    /// bytes = [bsqual] %x27 *BCHAR %x27.
    ("''", "h''"),
    /// BCHAR = %x20-26: a raw `"`; and `"\'"`.
    (#"'a"b\'c'"#, "h'6122622763'"),
    /// BCHAR = SESC.
    (#"'\n\u{27}\u00e9'"#, "h'0a27c3a9'"),
    /// BCHAR = NONASCII, as UTF-8.
    ("'é'", "h'c3a9'"),
    /// BCHAR = CRLF: a raw LF is LF.
    ("'a\nb'", "h'610a62'"),
    /// BCHAR = CRLF: a raw CRLF is LF too (design §5.1, DT-10), as the grammar makes it one line break.
    ("'a\r\nb\r\n'", "h'610a620a'"),
    /// bsqual = "h": two hex digits a byte, either case, and `H` (DT-01).
    ("h'0102'", "h'0102'"), ("h'AbCd'", "h'abcd'"), ("H'0A'", "h'0a'"), ("h''", "h''"),
    /// bsqual = "h": spaces and line breaks anywhere, even between the nibbles (DT-08).
    ("h' 01\n02\r\n0 3 '", "h'010203'"),
    /// bsqual = "h": a comment, ended by a line break or by the closing quote (RFC 9682 App. B.2, DT-04).
    ("h'00 ; first\n01 ; second'", "h'0001'"),
    /// bsqual = "h": escapes come first (RFC 9682 App. B.2, DT-07), so `\u{34}` is a digit and `\n` a line break.
    (#"h'\u{34}1\n42'"#, "h'4142'"),
    /// bsqual = "h": an apostrophe in a comment is `\'` (RFC 9682 App. B.2, DT-07).
    ("h'00 ; don\\'t\n'", "h'00'"),
    /// bsqual = "b64": base64 with padding.
    ("b64'AQID'", "h'010203'"), ("b64'AQI='", "h'0102'"), ("b64'AQ=='", "h'01'"),
    /// bsqual = "b64": padding is optional (DT-09).
    ("b64'AQI'", "h'0102'"), ("b64'AQ'", "h'01'"),
    /// bsqual = "b64": either alphabet (RFC 9741 §2.1, DT-09), and `B64` (DT-01).
    ("b64'-_8'", "h'fbff'"), ("b64'+/8'", "h'fbff'"), ("B64'AQ'", "h'01'"),
    /// bsqual = "b64": pad bits are not checked (DT-09).
    ("b64'AR'", "h'01'"),
    /// bsqual = "b64": spaces, line breaks and comments anywhere.
    ("b64' AQ\nID ; c'", "h'010203'"), ("b64''", "h''"),
  ]

  @Test(arguments: byteStrings)
  func readsByteStrings(literal: String, value: String) {
    #expect(Self.value(literal) == value)
  }

  static let invalidByteStrings: [(String, Range<Int>)] = [
    /// BCHAR has no other escape (DT-06).
    (#"'\x'"#, 5..<7), (#"'\a'"#, 5..<7),
    /// BCHAR: a CR only before an LF, no tab (DT-10).
    ("'a\rb'", 6..<7), ("'a\tb'", 6..<7),
    /// bytes: a closing quote.
    ("'abc", 4..<8), ("h'00", 4..<8),
    /// bsqual = "h": an odd number of digits has no value (DT-08).
    ("h'0'", 4..<8), ("h'012'", 4..<10),
    /// bsqual = "h": only hex digits and S.
    ("h'0g'", 4..<9), (#"h'00\u{0}'"#, 4..<14),
    /// bsqual = "h": a comment holds PCHAR, which has no tab, even from an escape.
    (#"h'00 ; a\tb'"#, 4..<16),
    /// bsqual = "h": an escaped CR not before an LF is not S.
    (#"h'00\r'"#, 4..<11),
    /// bsqual = "b64": one character in the last group is no byte (DT-09).
    ("b64'A'", 4..<10), ("b64'AQIDB'", 4..<14),
    /// bsqual = "b64": padding only at the end, and only what the last group lacks (DT-09, RFC 4648 §4).
    ("b64'A=Q='", 4..<13), ("b64'AQ='", 4..<12), ("b64'AQ==='", 4..<14), ("b64'AQID='", 4..<14),
    ("b64'===='", 4..<13), ("b64'AQID=='", 4..<15), ("b64'AQID===='", 4..<17), ("b64'AQ======'", 4..<17),
    /// bsqual = "b64": only the two alphabets.
    ("b64'A*'", 4..<11),
  ]

  @Test(arguments: invalidByteStrings)
  func rejectsByteStrings(literal: String, offsets: Range<Int>) throws {
    let diagnostic = try #require(syntaxDiagnostic("a = " + literal))
    #expect(diagnostic.code == .syntax)
    #expect(diagnostic.span?.utf8Offsets == offsets, "\(diagnostic.message)")
  }

  @Test func aByteStringLineBreakStartsALine() throws {
    let diagnostic = try #require(syntaxDiagnostic("a = 'x\r\ny'\nb = !"))
    #expect(diagnostic.span == CDDLSpan(source: "t", utf8Offsets: 15..<16, line: 3, column: 5))
  }

  @Test func equalLiteralsShareTheirString() throws {
    let ast = try parseCDDL(#"a = "x" b = 'x' c = h'78' d = "\u0078""#)
    let strings = ast.rules.map { rule -> Int32? in
      switch ast.nodes[Int(ast.children(rule).last!)].kind {
      case .text(let string), .bytes(let string): string
      default: nil
      }
    }
    #expect(Set(strings).count == 1)
    #expect(ast.strings == [[0x78]])
  }
}
