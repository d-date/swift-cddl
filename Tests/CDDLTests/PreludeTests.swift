import Testing

@testable import CDDL

/// RFC 8610 Appendix D: what lowering makes of every name of the prelude (design §5.6), as ``dump(_:type:)``
/// renders it. A name the prelude defines by another name shows that name.
@Suite struct PreludeTests {
  static let names: [(String, String)] = [
    /// `any = #`
    ("any", "any"),
    /// `uint = #0`
    ("uint", "#0"),
    /// `nint = #1`
    ("nint", "#1"),
    /// `int = uint / nint`
    ("int", "(uint / nint)"),
    /// `bstr = #2`
    ("bstr", "#2"),
    /// `bytes = bstr`
    ("bytes", "bstr"),
    /// `tstr = #3`
    ("tstr", "#3"),
    /// `text = tstr`
    ("text", "tstr"),
    /// `tdate = #6.0(tstr)`: no `.regexp` (design §5.6).
    ("tdate", "#6.0(tstr)"),
    /// `time = #6.1(number)`
    ("time", "#6.1(number)"),
    /// `number = int / float`
    ("number", "(int / float)"),
    /// `biguint = #6.2(bstr)`
    ("biguint", "#6.2(bstr)"),
    /// `bignint = #6.3(bstr)`
    ("bignint", "#6.3(bstr)"),
    /// `bigint = biguint / bignint`
    ("bigint", "(biguint / bignint)"),
    /// `integer = int / bigint`
    ("integer", "(int / bigint)"),
    /// `unsigned = uint / biguint`
    ("unsigned", "(uint / biguint)"),
    /// `decfrac = #6.4([e10: int, m: integer])`
    ("decfrac", "#6.4([(\"e10\" ^=> int, \"m\" ^=> integer)])"),
    /// `bigfloat = #6.5([e2: int, m: integer])`
    ("bigfloat", "#6.5([(\"e2\" ^=> int, \"m\" ^=> integer)])"),
    /// `eb64url = #6.21(any)`
    ("eb64url", "#6.21(any)"),
    /// `eb64legacy = #6.22(any)`
    ("eb64legacy", "#6.22(any)"),
    /// `eb16 = #6.23(any)`
    ("eb16", "#6.23(any)"),
    /// `encoded-cbor = #6.24(bstr)`
    ("encoded-cbor", "#6.24(bstr)"),
    /// `uri = #6.32(tstr)`
    ("uri", "#6.32(tstr)"),
    /// `b64url = #6.33(tstr)`
    ("b64url", "#6.33(tstr)"),
    /// `b64legacy = #6.34(tstr)`
    ("b64legacy", "#6.34(tstr)"),
    /// `regexp = #6.35(tstr)`
    ("regexp", "#6.35(tstr)"),
    /// `mime-message = #6.36(tstr)`
    ("mime-message", "#6.36(tstr)"),
    /// `cbor-any = #6.55799(any)`
    ("cbor-any", "#6.55799(any)"),
    /// `float16 = #7.25`: every binary16 (design §6.11.3).
    ("float16", "binary16"),
    /// `float32 = #7.26`
    ("float32", "binary32"),
    /// `float64 = #7.27`
    ("float64", "binary64"),
    /// `float16-32 = float16 / float32`
    ("float16-32", "(float16 / float32)"),
    /// `float32-64 = float32 / float64`
    ("float32-64", "(float32 / float64)"),
    /// `float = float16-32 / float64`
    ("float", "(float16-32 / float64)"),
    /// `false = #7.20`
    ("false", "#7.20"),
    /// `true = #7.21`
    ("true", "#7.21"),
    /// `bool = false / true`
    ("bool", "(false / true)"),
    /// `nil = #7.22`
    ("nil", "#7.22"),
    /// `null = nil`
    ("null", "nil"),
    /// `undefined = #7.23`
    ("undefined", "#7.23"),
  ]

  static let program = try! readCDDL("a = int")

  @Test(arguments: names)
  func lowers(name: String, tree: String) throws {
    let id = try #require(Self.program.typeRules[name])
    #expect(dump(Self.program, type: id) == tree)
    // Design §5.4: the prelude has no span a report could show.
    #expect(Self.program.typeOrigins[Int(id)].span == -1)
  }

  /// App. D: the table above is the whole prelude.
  @Test func hasNoOtherName() {
    #expect(Set(Self.program.typeRules.keys) == Set(Self.names.map(\.0) + ["a"]))
    #expect(Self.program.groupRules.isEmpty)
  }
}
