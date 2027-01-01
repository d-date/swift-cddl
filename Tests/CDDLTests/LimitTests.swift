import Testing

@testable import CDDL

/// Design §10.1: the schema-side limits. Lowering makes each rule once (design §5.6), so schemas that double at each
/// rule stay linear in `maxNodes`; a generic rule that makes a new instance at each step stops at `maxNodes`; and
/// left recursion, which would let matching loop without consuming anything, is rejected at load (design §5.8).
@Suite struct LimitTests {
  /// Rules `name0` to `name<k>`, each but the first naming the one before twice.
  static func doubling(_ k: Int, top: String, first: String, step: (String) -> String, name: String) -> String {
    var text = top + "\n" + "\(name)0 = \(first)\n"
    for i in 1...k { text += "\(name)\(i) = \(step("\(name)\(i - 1)"))\n" }
    return text
  }

  static func nodes(_ program: Program) -> Int { program.types.count + program.groups.count + program.lists.count }

  /// RFC 8610 §2.2.2.2 (DT-28, B-F2): `&g22` names 2^22 entries, yet is one choice of two values.
  @Test func enumeratesADoublingGroupInLinearNodes() throws {
    let small = try readCDDL(Self.doubling(11, top: "m = &g11", first: "(a: 1 // b: 2)", step: { "(\($0) // \($0))" }, name: "g"))
    let large = try readCDDL(Self.doubling(22, top: "m = &g22", first: "(a: 1 // b: 2)", step: { "(\($0) // \($0))" }, name: "g"))
    #expect(dump(large, type: large.typeRules["m"]!) == "(1 / 2)")
    #expect(Self.nodes(large) - Self.nodes(small) <= 11 * 12)
  }

  /// RFC 8610 §3.8.1 (B-F2): a controller that names 2^24 choices of one constant is one set.
  @Test func foldsADoublingConstantInLinearNodes() throws {
    let small = try readCDDL(Self.doubling(12, top: "m = uint .size c12", first: "1", step: { "\($0) / \($0)" }, name: "c"))
    let large = try readCDDL(Self.doubling(24, top: "m = uint .size c24", first: "1", step: { "\($0) / \($0)" }, name: "c"))
    #expect(dump(large, type: large.typeRules["m"]!) == "(uint .size 1)")
    #expect(Self.nodes(large) - Self.nodes(small) <= 12 * 12)
  }

  /// RFC 8610 §3.10 (DT-25): each instance of `a` needs one of `a<[T]>`, so only `maxNodes` stops the load.
  @Test(arguments: [1_000, 100_000])
  func stopsAGenericRuleThatGrows(maxNodes: Int) throws {
    let diagnostic = try #require(schemaDiagnostic("t = a<int>\na<T> = [a<[T]>]", maxNodes: maxNodes))
    #expect(diagnostic.code == .limitExceeded)
    #expect(diagnostic.message.contains("\(maxNodes)"))
  }

  static let leftRecursive = [
    /// Appendix A: a type choice that starts with itself.
    "t = t / int",
    /// As above, through an alias.
    "t = u\nu = t / int",
    /// Design §5.8: a control's target is the same data item.
    "t = t .and int",
    /// A group choice that starts with itself.
    "g = (g // x: int)",
    /// A group reached after a nullable entry.
    "g = (? x: int, ? g)",
    /// RFC 8610 §3.7: `~` puts the array's own group at its start.
    "a = [~a, int]",
  ]

  @Test(arguments: leftRecursive)
  func rejectsLeftRecursion(source: String) {
    #expect(schemaDiagnostic(source)?.code == .leftRecursion)
  }

  static let rightRecursive = [
    /// Design §5.8: an entry consumes a member before `g` comes again.
    "a = {g}\ng = (x: int, ? g)",
    /// RFC 8610 §3.4: an array is one data item, so its contents are another.
    "t = [* t]",
    /// As above, in a choice.
    "t = int / [t]",
    /// RFC 8610 §3.8.4: the payload is another data item.
    "t = bstr .cbor t",
    /// A tag's content is another data item.
    "t = #6.1(t) / int",
  ]

  @Test(arguments: rightRecursive)
  func readsRecursionThatConsumes(source: String) {
    #expect(schemaDiagnostic(source) == nil)
  }
}
