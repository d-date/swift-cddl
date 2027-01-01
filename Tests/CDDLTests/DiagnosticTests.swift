import Testing

@testable import CDDL

/// Design §7: every ``CDDLDiagnostic/Code`` that reading a schema gives, with its span. Syntax errors of the parser
/// are in ``RFC8610GrammarTests``; these are the ones of resolution, lowering and the static checks (design §5.4 to
/// §5.8).
@Suite struct DiagnosticTests {
  static let diagnostics: [(String, CDDLDiagnostic.Code, Range<Int>, Int, Int)] = [
    // MARK: syntax
    /// RFC 8610 §2.2.3: the major type is 0 to 7; the span is the representation type.
    ("a = #8", .syntax, 4..<6, 1, 5),
    /// Design §6.11.3: `#0` to `#5` take a number up to 31.
    ("a = #0.32", .syntax, 4..<9, 1, 5),

    // MARK: undefinedName
    /// RFC 8610 §3.9: only a socket may stay undefined; the span is the name.
    ("a = [b]", .undefinedName, 5..<6, 1, 6),
    /// Design §5.4: a generic rule no one instantiates is checked too.
    ("a = int\ng<T> = [T, x]", .undefinedName, 19..<20, 2, 12),
    /// RFC 8610 §3.10: a parameter is a name only in its own rule.
    ("a = T\ng<T> = T", .undefinedName, 4..<5, 1, 5),

    // MARK: duplicateRule
    /// RFC 8610 Appendix C: `=` twice with two expressions; the span is the second name.
    ("a = int\na = tstr", .duplicateRule, 8..<9, 2, 1),
    /// App. C: `=` after `/=`.
    ("a /= int\na = tstr", .duplicateRule, 9..<10, 2, 1),
    /// App. D: the prelude follows the specification, so the span is the specification's rule.
    ("int = tstr", .duplicateRule, 0..<3, 1, 1),
    /// App. C and D: a plug for a prelude name, which the prelude then defines with `=`.
    ("int /= tstr", .duplicateRule, 0..<3, 1, 1),

    // MARK: kindMismatch
    /// RFC 8610 §3.7: `~` takes a map, an array or a tag; the span is the unwrap.
    ("a = [~int]", .kindMismatch, 5..<9, 1, 6),
    /// §3.9: `/=` on a group; the span is the plug's name.
    ("g = (x: int)\ng /= int", .kindMismatch, 13..<14, 2, 1),
    /// §3.9: `//=` on a type.
    ("t = int\nt //= (x: int)", .kindMismatch, 8..<9, 2, 1),
    /// Appendix C: a group name where a type is needed.
    ("a = int / g\ng = (x: int)", .kindMismatch, 10..<11, 1, 11),
    /// §2.2.2.2: `&` over a type.
    ("a = &t\nt = int", .kindMismatch, 5..<6, 1, 6),

    // MARK: genericArguments
    /// RFC 8610 §3.10: as many arguments as parameters; the span is the name with its arguments.
    ("a = g<int, int>\ng<T> = [T]", .genericArguments, 4..<15, 1, 5),
    /// §3.10: a generic rule needs its arguments.
    ("a = g\ng<T> = [T]", .genericArguments, 4..<5, 1, 5),
    /// §3.10: a rule without parameters takes none.
    ("a = b<int>\nb = int", .genericArguments, 4..<10, 1, 5),

    // MARK: leftRecursion
    /// Appendix A: a type that reaches itself; the span is the rule.
    ("t = t / int", .leftRecursion, 0..<11, 1, 1),
    /// Appendix A: a group that reaches itself after a nullable entry.
    ("a = {g}\ng = (? x: int, ? g)", .leftRecursion, 8..<27, 2, 1),

    // MARK: unknownControl
    /// RFC 8610 §3.8: no RFC defines `.foo`; the span is the control.
    ("a = int .foo 1", .unknownControl, 4..<14, 1, 5),

    // MARK: invalidControl
    /// RFC 8610 §3.8.6: `.lt` compares with a number.
    ("a = uint .lt \"b\"", .invalidControl, 4..<16, 1, 5),
    /// §3.8.6: one number, not a type.
    ("a = uint .lt int", .invalidControl, 4..<16, 1, 5),

    // MARK: unsupported
    /// Design §6.11.1: integer literals beyond 2^64 - 1; the span is the literal.
    ("a = 18446744073709551616", .unsupported, 4..<24, 1, 5),
    /// RFC 8610 §2.2.2.1: an integer and a float bound; the span is the range.
    ("a = 0..10.0", .unsupported, 4..<11, 1, 5),
    /// Design §5.4: a plug with generic parameters; the span is its name.
    ("g<T> = [T]\ng<T> /= int", .unsupported, 11..<12, 2, 1),
    /// Design §3.1: a control of a later version.
    ("a = tstr .regexp \"a\"", .unsupported, 4..<20, 1, 5),
    /// Design §6.9: `.size` on a uint counts with a set of integers.
    ("a = uint .size uint", .unsupported, 4..<19, 1, 5),
    /// As above, with a uint among the target's choices, through aliases.
    ("a = t .size tstr\nt = tstr / u\nu = uint", .unsupported, 4..<16, 1, 5),
    /// Design §6.9 (DT-36): `.eq` compares with one scalar, and a choice of two is a constant that is none.
    ("a = int .eq (1 / 2)", .unsupported, 4..<19, 1, 5),
    /// As above, for `.ne`.
    ("a = tstr .ne (\"x\" / \"y\")", .unsupported, 4..<24, 1, 5),
    /// As above, for `.default` (DT-37).
    ("a = {? x: int .default (1 / 2)}", .unsupported, 10..<30, 1, 11),
  ]

  @Test(arguments: diagnostics)
  func reportsWhereTheErrorIs(source: String, code: CDDLDiagnostic.Code, offsets: Range<Int>, line: Int, column: Int) throws {
    let diagnostic = try #require(schemaDiagnostic(source))
    #expect(diagnostic.code == code, "\(diagnostic.message)")
    #expect(diagnostic.span == CDDLSpan(source: "t", utf8Offsets: offsets, line: line, column: column), "\(diagnostic.message)")
  }

  /// Design §5.6: the prelude has no spans, so a limit reached while lowering it points into the specification.
  @Test(arguments: [5, 10, 20, 50, 80, 90, 95])
  func limitsPointIntoTheSpecification(maxNodes: Int) throws {
    let diagnostic = try #require(schemaDiagnostic("a = [int, tstr]", maxNodes: maxNodes))
    #expect(diagnostic.code == .limitExceeded)
    #expect(diagnostic.span?.source == "t")
  }

  /// RFC 8610 §3.10: one argument is one.
  @Test func countsOneArgumentInTheSingular() throws {
    #expect(try #require(schemaDiagnostic("a = g<int, int>\ng<T> = [T]")).message.hasPrefix("g takes 1 generic argument, not 2"))
    #expect(try #require(schemaDiagnostic("a = g\ng<T> = [T]")).message.hasPrefix("g is generic and needs 1 argument "))
  }

  /// Design §5.6: `maxNodes` is checked before the first node; the span is the rule being lowered.
  @Test func limitExceeded() throws {
    let diagnostic = try #require(schemaDiagnostic("a = int", maxNodes: 0))
    #expect(diagnostic.code == .limitExceeded)
    #expect(diagnostic.span == CDDLSpan(source: "t", utf8Offsets: 0..<7, line: 1, column: 1))
  }

  static let empty = [
    /// RFC 9682 §3.1: no rule at all.
    "",
    /// As above, with only a comment.
    "; nothing\n",
  ]

  /// RFC 9682 §3.1: a specification defines at least one rule; there is no place to point at.
  @Test(arguments: empty)
  func noRules(source: String) throws {
    let diagnostic = try #require(schemaDiagnostic(source))
    #expect(diagnostic.code == .noRules)
    #expect(diagnostic.span == nil)
  }

  /// Design §5.4: the name of the prelude's rule in the message, where the span cannot point.
  @Test func namesThePreludeInTheMessage() throws {
    let diagnostic = try #require(schemaDiagnostic("int = tstr"))
    #expect(diagnostic.message.contains("prelude"))
  }
}
