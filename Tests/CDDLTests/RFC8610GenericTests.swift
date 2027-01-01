import Testing

@testable import CDDL

/// RFC 8610 §3.10 generics as design §5.5 instantiates them: bound at the use, read in the caller's scope, shadowing,
/// and one instance per rule and arguments, so recursion through the same arguments ends. Trees are written as
/// ``dump(_:type:)`` renders them; `…` is an instance met again.
@Suite struct RFC8610GenericTests {
  static let instances: [(String, String, String)] = [
    /// §3.10: parameters are bound to the arguments.
    ("t = pair<int, tstr>\npair<a, b> = [a, b]", "t", "[(int, tstr)]"),
    /// §3.10: the example, with literals and a range as arguments.
    (
      "messages = message<\"reboot\", \"now\"> / message<\"sleep\", 1..100>\nmessage<t, v> = {type: t, value: v}",
      "messages",
      "({(\"type\" ^=> \"reboot\", \"value\" ^=> \"now\")} / {(\"type\" ^=> \"sleep\", \"value\" ^=> 1..100)})"
    ),
    /// DT-25: a parameter shadows the prelude name.
    ("a = g<tstr>\ng<int> = [int]", "a", "[tstr]"),
    /// §3.10: generic rules name groups too.
    ("a = [g<int>]\ng<T> = (T, T)", "a", "[(int, int)]"),
    /// DT-25: a group passed by name is an argument that the body uses as a group.
    ("a = {g<h>}\ng<T> = (T)\nh = (x: int)", "a", "{\"x\" ^=> int}"),
    /// Design §5.5: a parameter passed on is the same instance, so the recursion ends.
    ("t = tree<int>\ntree<T> = [T, * tree<T>]", "t", "[(int, 0* …)]"),
    /// Design §5.5: an argument that mentions no parameter means the same in every instance.
    ("a = g<int>\ng<T> = [T, * g<uint>]", "a", "[(int, 0* [(uint, 0* …)])]"),
    /// §3.10: an argument is read where it is written, so it sees the caller's parameters.
    ("a = g<int>\ng<T> = h<[T]>\nh<U> = {x: U}", "a", "{\"x\" ^=> [int]}"),
    /// §3.10: arguments are type1, so controls and ranges too.
    ("a = g<tstr .size 3>\ng<T> = [T]", "a", "[(tstr .size 3)]"),
    /// §3.10: a generic rule may use its parameter as a constant.
    ("a = g<5>\ng<N> = uint .lt N", "a", "(uint .lt 5)"),
    /// §3.10: an argument may itself instantiate a generic rule.
    ("a = g<g<int>>\ng<T> = [T]", "a", "[[int]]"),
    /// §3.7 with §3.10: `~` follows an argument to its definition.
    ("a = g<[int, tstr]>\ng<T> = [~T, bool]", "a", "[((int, tstr), bool)]"),
    /// §2.2.2.2 with §3.10: `&` over a group argument.
    ("a = g<h>\ng<T> = &T\nh = (x: 1, y: 2)", "a", "(1 / 2)"),
  ]

  @Test(arguments: instances)
  func instantiates(source: String, rule: String, tree: String) {
    #expect(dumpRule(source, rule) == tree)
  }

  @Test func instantiatesOnceForEachRuleAndArguments() throws {
    // Both uses of tree<T> in the body are the caller's instance, so the IR stays small however deep the values go.
    let prelude = try readCDDL("t = int").types.count
    let program = try readCDDL("t = tree<int>\ntree<T> = [T, * tree<T>, ? tree<T>]")
    #expect(program.types.count - prelude < 10)
  }

  @Test func genericRulesNoOneUsesAreCheckedButNotLowered() throws {
    let program = try readCDDL("a = int\ng<T> = [T, tstr]")
    #expect(program.genericRules == ["g"])
    #expect(program.typeRules["g"] == nil)
    #expect(schemaDiagnostic("a = int\ng<T> = [T, nosuch]")?.code == .undefinedName)
  }
}
