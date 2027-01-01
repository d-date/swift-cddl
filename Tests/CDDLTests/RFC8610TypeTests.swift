import Testing

@testable import CDDL

/// How lowering (design §5.6) makes the IR of RFC 8610's types: values and ranges (§2.2.2.1), `&` (§2.2.2.2),
/// representation types (§2.2.3, design §6.11.3), occurrences (§3.2), map keys and cuts (§3.5), `~` (§3.7) and
/// controls with their constant controllers folded (§3.8); and which maps need key order (design §6.4.3). Trees are
/// written as ``dump(_:type:)`` renders them.
@Suite struct RFC8610TypeTests {
  static let lowerings: [(String, String)] = [
    // MARK: Values (§2.2.1, design §6.11)
    /// §2.2.1: an integer literal.
    ("a = -1", "-1"),
    /// Design §6.11.1: the ends of what 0.1 reads.
    ("a = [-18446744073709551616, 18446744073709551615]", "[(-18446744073709551616, 18446744073709551615)]"),
    /// §2.2.1: a float literal.
    ("a = 1.5", "1.5"),
    /// §2.2.1: text and byte string literals.
    ("a = [\"x\", h'0102', 'ab']", "[(\"x\", h'0102', h'6162')]"),

    // MARK: Ranges (§2.2.2.1, DT-50)
    /// `..` includes the upper bound.
    ("a = 1..3", "1..3"),
    /// `...` excludes it.
    ("a = 1...3", "1..2"),
    /// lower > upper is empty, on purpose (design §6.11.1).
    ("a = 3..1", "{}"),
    /// Negative bounds.
    ("a = -2..-1", "-2..-1"),
    /// Float bounds.
    ("a = 0.5..1.5", "0.5..1.5"),
    /// Bounds named by rules are constants.
    ("a = lo .. hi\nlo = 1\nhi = 3", "1..3"),

    // MARK: Choices from groups (§2.2.2.2, DT-28)
    /// The values of the entries, in order.
    ("a = &g\ng = (a: 1, b: 2)", "(1 / 2)"),
    /// Keys and occurrences are dropped, and group choices join.
    ("a = &(? a: 1 // b: 2)", "(1 / 2)"),
    /// §2.2.2.2: a group named inside contributes its choice.
    (
      "extended-color = &(\n  basecolors,\n  orange: 8,  pink: 9,  purple: 10,  brown: 11,\n)\nbasecolors = (\n  black: 0,  red: 1,  green: 2,  yellow: 3,\n  blue: 4,  magenta: 5,  cyan: 6,  white: 7,\n)",
      "((0 / 1 / 2 / 3 / 4 / 5 / 6 / 7) / 8 / 9 / 10 / 11)"
    ),
    /// §3.9: a group socket contributes its plugs.
    ("a = &(x: 1, $$g)\n$$g //= (y: 2)", "(1 / 2)"),
    /// §3.9: an undefined group socket contributes nothing.
    ("a = &$$g", "never"),
    /// §3.7: `~` inside `&(…)` contributes the array's values.
    ("a = &(~b, 3)\nb = [1, 2]", "((1 / 2) / 3)"),
    /// A group that recurses on the right: `&` is the least fixed point, the values of its entries.
    ("b = &g\na = [g]\ng = (x: 1, ? g)", "1"),
    /// As above, through two groups.
    ("a = &g\ng = (x: 1, ? h)\nh = (y: 2, ? g)", "(1 / 2)"),
    /// As above, through `~` of an array.
    ("a = &g\ng = (x: 1, ? ~b)\nb = [g]", "1"),
    /// As above, where the cycle also names a group outside it.
    ("a = &g\ng = (x: 1, ? h)\nh = (y: 2, ? g, k)\nk = (z: 3)", "(1 / 2 / 3)"),

    // MARK: Representation types (§2.2.3, design §6.11.3)
    /// `#N` without a number: the major type.
    ("a = [#0, #3, #6, #7]", "[(#0, #3, #6, #7)]"),
    /// `#0.n` is a value set, and 24 to 27 are argument widths (DT-24).
    ("a = [#0.5, #1.0, #0.24, #2.27]", "[(#0.5, #1.0, #0.24, #2.27)]"),
    /// 28 to 30 are empty; 31 is indefinite length, so every string and none of the integers.
    ("a = [#0.28, #2.31, #0.31]", "[(never, #2, never)]"),
    /// `#6.n`: a tag number, any content; `#6(t)`: any number.
    ("a = [#6.32, #6(tstr), #6.32(tstr)]", "[(#6.32, #6(tstr), #6.32(tstr))]"),
    /// RFC 9682 §3.2: a type as the tag number.
    ("a = #6.<1 / 2>(tstr)", "#6.<(1 / 2)>(tstr)"),
    /// `#7.n`: simple values, 24 for 32 to 255, float widths as value sets, and empty beyond.
    ("a = [#7.20, #7.24, #7.25, #7.27, #7.28]", "[(#7.20, simple{32..255}, binary16, binary64, never)]"),
    /// RFC 9682 §3.2: a type as the head number of major type 7.
    ("a = #7.<20..23>", "#7.<20..23>"),
    /// `#`: any data item.
    ("a = #", "any"),

    // MARK: Occurrences (§3.2, design §5.7)
    /// `n*m` on an entry; 1*1 shows as nothing.
    ("a = [2*2 int, ? tstr, + bool]", "[(2*2 int, 0*1 tstr, 1* bool)]"),
    /// DT-14: `0*0` is the empty sequence.
    ("a = [0*0 int]", "[()]"),
    /// DT-14: n > m matches nothing.
    ("a = [3*2 int]", "[never]"),
    /// Design §5.7: bounds are compared before they are clamped, so this is never on every platform.
    ("a = {2147483648*2147483647 (? x: int)}", "{never}"),
    /// Design §5.7: bounds clamp to Int32.max.
    ("a = [1*4294967296 int]", "[1*2147483647 int]"),
    /// An occurrence on a group is a repetition.
    ("a = [* (int, tstr), + (? int)]", "[(0* (int, tstr), 1* 0*1 int)]"),

    // MARK: Maps (§3.5)
    /// §3.5.1: a bareword key is its text, and `:` always cuts (§3.5.4).
    ("a = {x: int, 1: tstr}", "{(\"x\" ^=> int, 1 ^=> tstr)}"),
    /// §3.5.4: `=>` does not cut unless `^` says so.
    ("a = {tstr => int, tstr ^ => bool}", "{(tstr => int, tstr ^=> bool)}"),

    // MARK: Unwrapping (§3.7, DT-27)
    /// `~` follows aliases to the array's group.
    ("a = [~b]\nb = c\nc = [int]", "[int]"),
    /// `~` gives a map's group.
    ("a = {~b, c: int}\nb = {x: int}", "{(\"x\" ^=> int, \"c\" ^=> int)}"),
    /// `~` gives a tag's content type.
    ("a = [~time]", "[number]"),
    /// An occurrence on an unwrapped group repeats it.
    ("a = [* ~b]\nb = [int, tstr]", "[0* (int, tstr)]"),
    /// §3.7: the example.
    (
      "advanced-header = [\n  ~basic-header,\n  field3: bytes,\n  field4: ~time,\n]\nbasic-header = [\n  field1: int,\n  field2: text,\n]",
      "[((\"field1\" ^=> int, \"field2\" ^=> text), \"field3\" ^=> bytes, \"field4\" ^=> number)]"
    ),

    // MARK: Controls (§3.8, design §5.6)
    /// §3.8.1: a constant controller is one value-set node.
    ("a = bstr .size 32", "(bstr .size 32)"),
    /// §3.8.1: on a uint, a range of byte counts.
    ("a = uint .size (1..4)", "(uint .size 1..4)"),
    /// Design §5.6: a controller named by a rule is folded too.
    ("a = uint .lt n\nn = 10", "(uint .lt 10)"),
    /// Design §5.6: a choice of constants is one set.
    ("a = uint .bits (0 / 8)", "(uint .bits {0, 8})"),
    /// Design §5.6: simple values are constants.
    ("a = bool .eq true", "(bool .eq #7.21)"),
    /// Design §6.9 (DT-36): a controller that is no constant stays a type, for membership.
    ("a = tstr .ne (tstr .size 1)", "(tstr .ne (tstr .size 1))"),
    /// §3.8.4: the controller of `.cbor` is any type.
    ("a = bstr .cbor [int]", "(bstr .cbor [int])"),
    /// §3.8.4: `.cborseq` takes an array as its controller.
    ("a = bstr .cborseq [* int]", "(bstr .cborseq [0* int])"),
    /// §3.8.5: `.and` and `.within` take types.
    ("a = int .and (uint / -1)", "(int .and (uint / -1))"),
    /// §3.8.6: `.default` on an optional entry.
    ("a = {? x: uint .default 1}", "{0*1 \"x\" ^=> (uint .default 1)}"),
    /// §3.8.1: on a string, a controller that is no constant is matched at run time.
    ("a = bstr .size uint", "(bstr .size uint)"),
  ]

  /// Each row's tree is that of its first rule.
  @Test(arguments: lowerings)
  func lowers(source: String, tree: String) {
    #expect(dumpRule(source, String(source.prefix { $0 != " " })) == tree)
  }

  // MARK: Key order (design §6.4.3)

  static let keyOrder: [(String, Bool)] = [
    /// §6.4.3: an unbounded entry examines every candidate.
    ("a = {* tstr => int}", false),
    /// §6.4.3: a bounded entry with a type key may have more candidates than its bound.
    ("a = {1*2 tstr => int}", true),
    /// As above, with a cut.
    ("a = {? tstr ^ => int}", true),
    /// §6.4.3: a literal key has at most one candidate (RFC 8949 §5.6).
    ("a = {? \"x\" => int, y: int}", false),
    /// As above, with the literal named by a rule.
    ("a = {? k => int}\nk = \"x\"", false),
    /// As above, through aliases.
    ("a = {? k => int}\nk = j\nj = (\"x\")", false),
    /// A choice of two keys is no one value.
    ("a = {? (1 / 2) => int}", true),
    /// Through a named group and a group choice.
    ("a = {g // x: int}\ng = (1*1 tstr => int)", true),
    /// Not through another map.
    ("a = {x: {1*1 tstr => int}}", false),
    /// RFC 9052 §3: `* label => values` and literal keys.
    ("a = {? 1 => int, ? 4 => bstr, * label => values}\nlabel = int / tstr\nvalues = any", false),
  ]

  @Test(arguments: keyOrder)
  func marksMapsThatNeedKeyOrder(source: String, needed: Bool) throws {
    let program = try readCDDL(source)
    guard case .map(let group) = program.resolved(program.typeRules["a"]!) else {
      Issue.record("a is not a map")
      return
    }
    #expect(program.keyOrderNeeded[Int(group)] == needed)
  }

  @Test func foldsConstantControllersIntoOneNode() throws {
    // The IR's contract for Control (design §5.6): what .lt and .size read from the controller.
    let program = try readCDDL("a = [uint .lt n, uint .size (1 / 2 / 4), tstr .eq \"x\"]\nn = 10")
    let controls = program.controls
    #expect(controls.map(\.op) == [.lt, .size, .eq])
    #expect(program.literal(controls[0].controller) == .integer(Int65(10)))
    #expect(dump(program, type: controls[1].controller) == "{1..2, 4}")
    #expect(program.literal(controls[2].controller) == .text(Array("x".utf8)))
  }
}
