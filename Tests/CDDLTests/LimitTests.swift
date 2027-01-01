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

  /// Design §6.13 item 4: an instance holds its arguments, so they count against `maxNodes`, and a generic rule with
  /// many parameters that makes a new instance at each stage stops with no more arguments held than the limit.
  @Test func countsTheArgumentsOfEachInstance() throws {
    let parameters = (0..<50).map { "T\($0)" }
    let text =
      "a = g<\(Array(repeating: "int", count: 50).joined(separator: ", "))>\n"
      + "g<\(parameters.joined(separator: ", "))> = [g<[T0], \(parameters.dropFirst().joined(separator: ", "))>]"
    let (compiler, error) = try compiling(text, maxNodes: 20_000)
    #expect(error?.diagnostics.first?.code == .limitExceeded)
    #expect(compiler.instances.reduce(0) { $0 + $1.arguments.count } <= 20_000)
  }

  /// Design §6.13 item 4: rules that each add a value to the constant before them keep n sets of up to n values,
  /// which count against `maxNodes` as they are built, though the IR has a few nodes per rule.
  @Test func stopsConstantsThatGrowWithEachRule() {
    var text = "a = uint .bits c500\nc0 = 0\n"
    for i in 1...500 { text += "c\(i) = c\(i - 1) / \(2 * i)\n" }
    #expect(schemaDiagnostic(text, maxNodes: 50_000)?.code == .limitExceeded)
    #expect(schemaDiagnostic(text, maxNodes: 1_000_000) == nil)
  }

  /// Design §5.6, §6.13 item 4: `~` follows each alias once, however many uses name the chain.
  @Test func unwrapFollowsEachAliasOnce() throws {
    var text = "a = [" + (0..<200).map { "~a\($0)" }.joined(separator: ", ") + "]\n"
    for i in 0..<200 { text += "a\(i) = a\(i + 1)\n" }
    text += "a200 = [int]\n"
    let (compiler, error) = try compiling(text)
    #expect(error == nil)
    #expect(compiler.aliasSteps <= 2 * compiler.instances.count)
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
    /// Design §5.8 before §6.9: an alias cycle, though `.size` on a uint would also want c to be a constant.
    "a = uint .size c\nc = c",
    /// RFC 8610 §2.2.2.2: `&g` is the type of g's one entry, so t is t.
    "t = &g\ng = (x: t)",
    /// RFC 8610 §2.2.2.2: the value of y is the choice `&g` itself, so `&g` is `1 / &g`, where a group that g names
    /// would add its values (design §5.8 item 2).
    "a = &g\ng = (x: 1, y: &g)",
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
