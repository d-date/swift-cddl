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
    /// §2.2.1: parentheses only group, so `(T)` passed on is the parameter itself.
    ("t = tree<int>\ntree<T> = [T, * tree<(T)>]", "t", "[(int, 0* …)]"),
    /// As above, through another generic rule.
    ("t = tree<int>\ntree<T> = [T, * other<(T)>]\nother<U> = tree<U>", "t", "[(int, 0* …)]"),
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

  static let uninstantiated: [(String, CDDLDiagnostic.Code)] = [
    /// DT-16: a control that no RFC defines, in a rule that no one instantiates.
    ("a = int\ng<T> = int .foo 1", .unknownControl),
    /// DT-16: as above, on a parameter.
    ("a = int\ng<T> = T .foo 1", .unknownControl),
    /// DT-36: an ordering control needs a number, whatever its target.
    ("a = int\ng<T> = T .lt \"x\"", .invalidControl),
    /// DT-50: mixed bounds.
    ("a = int\ng<T> = [T, 0..10.0]", .unsupported),
    /// DT-12: a literal beyond 64 bits.
    ("a = int\ng<T> = [T, 18446744073709551616]", .unsupported),
    /// DT-27: `~` on a non-container.
    ("a = int\ng<T> = [~int, T]", .kindMismatch),
    /// Design §5.4 item 3: a controller is a type.
    ("a = int\ng<T> = [T, int .and h]\nh = (x: int)", .kindMismatch),
    /// DT-16: in the instance of another rule that such a rule needs.
    ("a = int\ng<T> = [T, h<int>]\nh<U> = U .foo 1", .unknownControl),
    /// DT-16: in an argument that mentions no parameter.
    ("a = int\ng<T> = [h<T, int .foo 1>]\nh<U, V> = [U, V]", .unknownControl),
    /// DT-50: a text bound, whatever the other bound is.
    ("a = int\ng<T> = \"a\"..T", .unsupported),
    /// Design §6.9: `.eq` compares with one value, whatever its target.
    ("a = int\ng<T> = T .eq (1 / 2)", .unsupported),
  ]

  /// Design §5.4 item 3, DT-16: what means the same in every instance is checked without one.
  @Test(arguments: uninstantiated)
  func checksWhatNoArgumentChanges(source: String, code: CDDLDiagnostic.Code) {
    #expect(schemaDiagnostic(source)?.code == code)
  }

  static let dependent = [
    /// §3.8.6: T may be a number.
    "a = int\ng<T> = uint .lt T",
    /// §3.7: T may be an array.
    "a = int\ng<T> = [~T]",
    /// §2.2.2.2: T may be a group.
    "a = int\ng<T> = &T",
    /// §2.2.2.1: T may be an integer.
    "a = int\ng<T> = 0..T",
    /// §3.10: T may be a group, and so may an argument passed by name.
    "a = int\ng<T> = {T, h<T, grp>}\nh<U, V> = (U, V)\ngrp = (x: int)",
    /// §3.10: g<T> reaches itself only in an instance.
    "a = int\ng<T> = g<T> / T",
  ]

  /// Design §5.5: what depends on an argument is checked in the instances, and there are none.
  @Test(arguments: dependent)
  func leavesWhatDependsOnAnArgument(source: String) {
    #expect(schemaDiagnostic(source) == nil)
  }

  @Test func genericRulesNoOneUsesAreCheckedButNotInTheRuleTables() throws {
    let program = try readCDDL("a = int\ng<T> = [T, tstr]")
    #expect(program.genericRules == ["g"])
    #expect(program.typeRules["g"] == nil)
    #expect(schemaDiagnostic("a = int\ng<T> = [T, nosuch]")?.code == .undefinedName)
  }
}
