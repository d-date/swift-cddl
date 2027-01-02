import CBOR
import Foundation
import Testing

@testable import CDDL

/// A program built through the Program API, so that the machine can be tested before lowering exists. Nodes come
/// from span 0 of rule `root` unless ``at(line:rule:)`` or ``inPrelude()`` says otherwise.
struct IRBuilder {
  var program = Program()
  var origin = Origin(span: 0, rule: 0)

  init() {
    program.spanTable = [CDDLSpan(source: "test.cddl", utf8Offsets: 0..<1, line: 1, column: 1)]
    program.ruleNames = ["root"]
  }

  /// Later nodes come from a new span on `line` of `rule`.
  mutating func at(line: Int, rule: String) {
    program.spanTable.append(CDDLSpan(source: "test.cddl", utf8Offsets: 0..<1, line: line, column: 1))
    program.ruleNames.append(rule)
    origin = Origin(span: Int32(program.spanTable.count - 1), rule: Int32(program.ruleNames.count - 1))
  }

  /// Later nodes come from the prelude, which has no spans.
  mutating func inPrelude() {
    origin = Origin(span: -1, rule: 0)
  }

  // MARK: Types

  mutating func type(_ node: TypeNode) -> TypeID { program.addType(node, origin) }
  mutating func any() -> TypeID { type(.any) }
  mutating func uint() -> TypeID { type(.majors(1)) }
  mutating func int() -> TypeID { type(.majors(0b11)) }
  mutating func bstr() -> TypeID { type(.majors(1 << 2)) }
  mutating func tstr() -> TypeID { type(.majors(1 << 3)) }
  mutating func float() -> TypeID { type(.majors(1 << 7)) }
  mutating func integer(_ value: Int64) -> TypeID { type(.integers(IntegerSet(Int65(value)))) }
  mutating func range(_ lower: Int64, _ upper: Int64) -> TypeID {
    type(.integers(IntegerSet(Int65(lower), Int65(upper), exclusive: false)))
  }
  mutating func number(_ value: Double) -> TypeID { type(.floats(FloatSet(value))) }

  mutating func text(_ text: String) -> TypeID {
    program.strings.append(Array(text.utf8))
    return type(.text(Int32(program.strings.count - 1)))
  }

  mutating func bytes(_ bytes: [UInt8]) -> TypeID {
    program.strings.append(bytes)
    return type(.bytes(Int32(program.strings.count - 1)))
  }

  mutating func choice(_ alternatives: TypeID...) -> TypeID { type(.choice(program.addList(alternatives))) }
  mutating func array(_ group: GroupID) -> TypeID { type(.array(group)) }

  /// `{group}`, picking in RFC 8949 §4.2.1 key order when `keyOrder` (design §6.4.3).
  mutating func map(_ group: GroupID, keyOrder: Bool = false) -> TypeID {
    program.keyOrderNeeded[Int(group)] = keyOrder
    return type(.map(group))
  }

  mutating func ref(_ body: TypeID) -> TypeID { type(.ref(body)) }

  /// `node` behind `links` `.ref`s, as a chain of aliases `a0 = a1`, …, `an = node` lowers.
  mutating func alias(_ node: TypeID, links: Int) -> TypeID {
    var node = node
    for _ in 0..<links { node = ref(node) }
    return node
  }
  mutating func tag(_ numbers: TagNumbers, _ content: TypeID?) -> TypeID { type(.tag(numbers, content: content)) }

  mutating func control(_ op: Control.Operator, _ target: TypeID, _ controller: TypeID) -> TypeID {
    program.controls.append(Control(op: op, target: target, controller: controller))
    return type(.control(Int32(program.controls.count - 1)))
  }

  /// A `.ref` to a body built later, for recursive rules: ``close(_:_:)`` points it there.
  mutating func forward() -> TypeID { type(.ref(-1)) }
  mutating func close(_ reference: TypeID, _ body: TypeID) { program.types[Int(reference)] = .ref(body) }

  // MARK: Groups

  mutating func group(_ node: GroupNode) -> GroupID { program.addGroup(node, origin) }

  /// `min*max key => value`, or `min*max key ^ => value` when `cut`; `max == -1` is unbounded.
  mutating func entry(_ min: Int32, _ max: Int32, _ key: TypeID, cut: Bool = false, _ value: TypeID) -> GroupID {
    group(.entry(key: key, cut: cut, value: value, min: min, max: max))
  }

  /// `min*max value`, without a key.
  mutating func entry(_ min: Int32, _ max: Int32, _ value: TypeID) -> GroupID {
    group(.entry(key: nil, cut: false, value: value, min: min, max: max))
  }

  /// `value`, once, without a key.
  mutating func entry(_ value: TypeID) -> GroupID { entry(1, 1, value) }

  /// `min*max "key": value`, which always cuts (RFC 8610 §3.5.4).
  mutating func colon(_ min: Int32 = 1, _ max: Int32 = 1, _ key: String, _ value: TypeID) -> GroupID {
    let key = text(key)
    return entry(min, max, key, cut: true, value)
  }

  mutating func sequence(_ children: GroupID...) -> GroupID { group(.sequence(program.addList(children))) }
  mutating func choice(groups alternatives: GroupID...) -> GroupID { group(.choice(program.addList(alternatives))) }
  mutating func repetition(_ min: Int32, _ max: Int32, _ body: GroupID) -> GroupID {
    group(.repetition(min: min, max: max, body: body))
  }
  mutating func ref(group body: GroupID) -> GroupID { group(.ref(body)) }

  // MARK: Running

  /// Runs the machine: whether `value` matches `root`, the steps taken, and the machine.
  func run(
    _ value: CBORValue,
    _ root: TypeID,
    options: CDDLValidationOptions = CDDLValidationOptions()
  ) throws(CDDLValidationError) -> (matched: Bool, steps: Int, machine: Machine) {
    var machine = Machine(program: program, options: options)
    let matched = try machine.matches(value, root)
    return (matched, Int(options.stepLimit - machine.budget.steps), machine)
  }

  /// Whether `value` matches `root`, without a limit in the way.
  func matches(_ value: CBORValue, _ root: TypeID) -> Bool {
    try! run(value, root, options: CDDLValidationOptions(maxSteps: .max)).matched
  }

  /// `runValidation` with `root` as the rule `root`.
  func validate(
    _ value: CBORValue,
    _ root: TypeID,
    options: CDDLValidationOptions = CDDLValidationOptions()
  ) throws(CDDLValidationError) -> CDDLMatch {
    var program = program
    program.typeRules["root"] = root
    program.root = "root"
    return try runValidation(SchemaStorage(program: program), value: value, rule: nil, options: options)
  }
}

typealias IRSchema = @Sendable (inout IRBuilder) -> TypeID

func cborMap(_ members: [(CBORValue, CBORValue)]) -> CBORValue { .map(try! CBORMap(members)) }

/// Design §6.2–§6.8: the machine on programs built by hand, as lowering would build them.
@Suite struct MachineTests {
  static func verdict(_ schema: IRSchema, _ value: CBORValue) -> Bool {
    var build = IRBuilder()
    let root = schema(&build)
    return build.matches(value, root)
  }

  // MARK: Types

  static let types: [(IRSchema, CBORValue, Bool)] = [
    /// RFC 8610 Appendix C, `type`: the first alternative that matches wins.
    ({ b in b.choice(b.tstr(), b.int()) }, 1, true),
    /// A choice matches when no alternative does not.
    ({ b in b.choice(b.tstr(), b.int()) }, .null, false),
    /// Design §5.7: the empty choice matches nothing.
    ({ b in b.type(.choice(0..<0)) }, 1, false),
    /// RFC 8610 §2.2.3: `#` matches anything.
    ({ b in b.any() }, [1, ["a": .null]], true),
    /// A `.ref` is its body.
    ({ b in b.ref(b.ref(b.integer(5))) }, 5, true),
    /// RFC 8610 §3.6: `#6.1(int)` matches tag 1 over an integer.
    ({ b in b.tag(.value(1), b.int()) }, .tagged(1, 5), true),
    /// The tag number must be 1.
    ({ b in b.tag(.value(1), b.int()) }, .tagged(2, 5), false),
    /// The content must match.
    ({ b in b.tag(.value(1), b.int()) }, .tagged(1, "x"), false),
    /// `#6.1` without content matches any content.
    ({ b in b.tag(.value(1), nil) }, .tagged(1, [1]), true),
    /// `#6` matches any tag.
    ({ b in b.tag(.any, nil) }, .tagged(99, 0), true),
    /// `#6` matches no untagged item.
    ({ b in b.tag(.any, nil) }, 0, false),
    /// Design §6.1: a bignum is a tag 2 over its bytes.
    ({ b in b.tag(.value(2), b.bstr()) }, .tagged(2, .bytes(Data([1]))), true),
    /// RFC 9682 §3.2: `#6.<1..3>(any)` takes the tag number as an unsigned integer.
    ({ b in b.tag(.type(b.range(1, 3)), b.any()) }, .tagged(3, "x"), true),
    /// A tag number outside the type.
    ({ b in b.tag(.type(b.range(1, 3)), b.any()) }, .tagged(4, "x"), false),
    /// A tag number of the type, over content that does not match.
    ({ b in b.tag(.type(b.range(1, 3)), b.int()) }, .tagged(2, "x"), false),
    /// RFC 9682 §3.2, design §6.11.3: `#7.<20..21>` holds `false` and `true`.
    ({ b in b.type(.simpleHead(b.range(20, 21))) }, false, true),
    /// `null` is simple value 22.
    ({ b in b.type(.simpleHead(b.range(20, 21))) }, .null, false),
    /// `#7.<24>` holds simple values 32 to 255.
    ({ b in b.type(.simpleHead(b.integer(24))) }, .simple(32), true),
    /// Simple value 32 is `#7.32` too.
    ({ b in b.type(.simpleHead(b.integer(32))) }, .simple(32), true),
    /// `#7.<25>` holds a float whose value binary16 holds, whatever its width.
    ({ b in b.type(.simpleHead(b.integer(25))) }, .double(1.5), true),
    /// binary16 does not hold 1.1.
    ({ b in b.type(.simpleHead(b.integer(25))) }, .double(1.1), false),
    /// Every float is `#7.27`.
    ({ b in b.type(.simpleHead(b.integer(27))) }, .double(1.1), true),
    /// A head number is not a float's bits.
    ({ b in b.type(.simpleHead(b.integer(27))) }, 27, false),
  ]

  @Test(arguments: types)
  func typesMatchOneItem(schema: IRSchema, value: CBORValue, expected: Bool) {
    #expect(Self.verdict(schema, value) == expected)
  }

  // MARK: Arrays (RFC 8610 Appendix A)

  static let arrays: [(IRSchema, CBORValue, Bool)] = [
    /// RFC 8610 §3.4: `[int]` takes exactly one element.
    ({ b in b.array(b.entry(b.int())) }, [1], true),
    /// Too few elements.
    ({ b in b.array(b.entry(b.int())) }, [], false),
    /// Every element must be consumed.
    ({ b in b.array(b.entry(b.int())) }, [1, 2], false),
    /// An array type matches only an array.
    ({ b in b.array(b.entry(0, -1, b.int())) }, ["a": 1], false),
    /// Appendix C: a member key in an array is an annotation only.
    ({ b in b.array(b.entry(1, 1, b.text("x"), b.int())) }, [1], true),
    /// Appendix A: `*` is greedy and never gives back, so `[* int, int]` never matches.
    ({ b in b.array(b.sequence(b.entry(0, -1, b.int()), b.entry(b.int()))) }, [1, 2], false),
    /// Appendix A: the first alternative that succeeds locks in: `[(int // int, int), tstr]`.
    (
      { b in
        let choice = b.choice(groups: b.entry(b.int()), b.sequence(b.entry(b.int()), b.entry(b.int())))
        return b.array(b.sequence(choice, b.entry(b.tstr())))
      }, [1, 2, "s"], false
    ),
    /// A failed alternative gives back what it took: `[(int, int // int), tstr]`.
    (
      { b in
        let choice = b.choice(groups: b.sequence(b.entry(b.int()), b.entry(b.int())), b.entry(b.int()))
        return b.array(b.sequence(choice, b.entry(b.tstr())))
      }, [1, "s"], true
    ),
    /// RFC 8610 §3.2: `?` may take nothing.
    ({ b in b.array(b.sequence(b.entry(0, 1, b.int()), b.entry(b.tstr()))) }, ["a"], true),
    /// `?` takes one when it can.
    ({ b in b.array(b.sequence(b.entry(0, 1, b.int()), b.entry(b.tstr()))) }, [1, "a"], true),
    /// `+` needs one.
    ({ b in b.array(b.entry(1, -1, b.int())) }, [], false),
    /// `+` takes all it can.
    ({ b in b.array(b.entry(1, -1, b.int())) }, [1, 2, 3], true),
    /// `2*3` needs two.
    ({ b in b.array(b.entry(2, 3, b.int())) }, [1], false),
    /// `2*3` takes three.
    ({ b in b.array(b.entry(2, 3, b.int())) }, [1, 2, 3], true),
    /// `2*3` takes no fourth.
    ({ b in b.array(b.entry(2, 3, b.int())) }, [1, 2, 3, 4], false),
    /// `* (int, tstr)` repeats the pair.
    ({ b in b.array(b.repetition(0, -1, b.sequence(b.entry(b.int()), b.entry(b.tstr())))) }, [1, "a", 2, "b"], true),
    /// A half pair is left over.
    ({ b in b.array(b.repetition(0, -1, b.sequence(b.entry(b.int()), b.entry(b.tstr())))) }, [1, "a", 2], false),
    /// `2*2 (int)` is `int, int`.
    ({ b in b.array(b.repetition(2, 2, b.entry(b.int()))) }, [1, 2], true),
    /// Design §6.2: an iteration that takes nothing satisfies the rest, so `[+ (? int)]` matches `[]`.
    ({ b in b.array(b.repetition(1, -1, b.entry(0, 1, b.int()))) }, [], true),
    /// `[(int // )]` matches `[]` through the empty alternative.
    ({ b in b.array(b.choice(groups: b.entry(b.int()), b.sequence())) }, [], true),
    /// RFC 8610 §3.9: `* $$undefined` takes nothing.
    ({ b in b.array(b.repetition(0, -1, b.group(.never))) }, [], true),
    /// `$$undefined` alone matches nothing.
    ({ b in b.array(b.group(.never)) }, [], false),
    /// A named group is its body: `g = (int, tstr)`, `[* g]`.
    ({ b in b.array(b.repetition(0, -1, b.ref(group: b.sequence(b.entry(b.int()), b.entry(b.tstr()))))) }, [1, "a", 2, "b"], true),
    /// Design §6.3: `t = [* t]` is sound, so `[["x"]]` does not match.
    (
      { b in
        let t = b.forward()
        b.close(t, b.array(b.entry(0, -1, t)))
        return t
      }, [["x"]], false
    ),
    /// `t = [* t]` matches nested empty arrays.
    (
      { b in
        let t = b.forward()
        b.close(t, b.array(b.entry(0, -1, t)))
        return t
      }, [[[]], []], true
    ),
  ]

  @Test(arguments: arrays)
  func arraysMatchAsAPEG(schema: IRSchema, value: CBORValue, expected: Bool) {
    #expect(Self.verdict(schema, value) == expected)
  }

  // MARK: Maps (RFC 8610 §3.5.3, §3.5.4; design §6.3's table)

  /// `* tstr => any`.
  static func wildcard(_ b: inout IRBuilder) -> GroupID { b.entry(0, -1, b.tstr(), b.any()) }

  static let maps: [(IRSchema, [(CBORValue, CBORValue)], Bool)] = [
    /// §3.5.4's first example: a value that does not match leaves the member for the wildcard ("does match").
    ({ b in b.map(b.sequence(b.entry(0, 1, b.text("optional-key"), b.int()), wildcard(&b))) }, [("optional-key", "nonsense")], true),
    /// §3.5.4 with `^ =>`: the key locks the member in, so the map fails.
    ({ b in b.map(b.sequence(b.entry(0, 1, b.text("optional-key"), cut: true, b.int()), wildcard(&b))) }, [("optional-key", "nonsense")], false),
    /// §3.5.4 with `:`, which always cuts.
    ({ b in b.map(b.sequence(b.colon(0, 1, "optional-key", b.int()), wildcard(&b))) }, [("optional-key", "nonsense")], false),
    /// Design §6.3: a value that does not match leaves the member for later entries: `{* tstr => int, * tstr => tstr}`.
    ({ b in b.map(b.sequence(b.entry(0, -1, b.tstr(), b.int()), b.entry(0, -1, b.tstr(), b.tstr()))) }, [("a", 1), ("b", "x")], true),
    /// RFC 9052 §3.1: `{? 4 => bstr, * label => values}` takes `{4: "Alice Lovelace"}` through the wildcard.
    (
      { b in
        b.map(b.sequence(b.entry(0, 1, b.integer(4), b.bstr()), b.entry(0, -1, b.choice(b.int(), b.tstr()), b.any())))
      }, [(4, "Alice Lovelace")], true
    ),
    /// Design §6.4.2 [boundedcut2]: a full cut entry examines no more members: `{1*1 tstr ^ => int, * tstr => tstr}`.
    ({ b in b.map(b.sequence(b.entry(1, 1, b.tstr(), cut: true, b.int()), b.entry(0, -1, b.tstr(), b.tstr())), keyOrder: true) }, [("a", 1), ("b", "x")], true),
    /// Appendix C's substitution [rep-cut-paren]: `{* (tstr ^ => int)}` is `{* tstr ^ => int}`.
    ({ b in b.map(b.repetition(0, -1, b.entry(1, 1, b.tstr(), cut: true, b.int())), keyOrder: true) }, [("a", 1), ("b", 2)], true),
    /// [rep-cut-entry]: `{* tstr ^ => int}`.
    ({ b in b.map(b.entry(0, -1, b.tstr(), cut: true, b.int())) }, [("a", 1), ("b", 2)], true),
    /// [plus-cut]: `{+ (tstr ^ => int)}`.
    ({ b in b.map(b.repetition(1, -1, b.entry(1, 1, b.tstr(), cut: true, b.int())), keyOrder: true) }, [("a", 1), ("b", 2)], true),
    /// [rep22-cut]: `{2*2 (tstr ^ => int)}`.
    ({ b in b.map(b.repetition(2, 2, b.entry(1, 1, b.tstr(), cut: true, b.int())), keyOrder: true) }, [("a", 1), ("b", 2)], true),
    /// [two-cuts]: `{tstr ^ => int, tstr ^ => int}` is `{2*2 (tstr ^ => int)}`.
    (
      { b in
        b.map(b.sequence(b.entry(1, 1, b.tstr(), cut: true, b.int()), b.entry(1, 1, b.tstr(), cut: true, b.int())), keyOrder: true)
      }, [("a", 1), ("b", 2)], true
    ),
    /// [rep-cut-fail]: the second iteration cuts on `"b"`.
    ({ b in b.map(b.repetition(0, -1, b.entry(1, 1, b.tstr(), cut: true, b.int())), keyOrder: true) }, [("a", 1), ("b", "x")], false),
    /// [disc-union]: `//` absorbs a cut failure: `{(kind: "a", x: int) // (kind: "b", y: int)}`.
    (
      { b in
        let a = b.sequence(b.colon(1, 1, "kind", b.text("a")), b.colon(1, 1, "x", b.int()))
        let c = b.sequence(b.colon(1, 1, "kind", b.text("b")), b.colon(1, 1, "y", b.int()))
        return b.map(b.choice(groups: a, c))
      }, [("kind", "b"), ("y", 1)], true
    ),
    /// [cut-alt-wild]: `{("x": int) // (* tstr => any)}`.
    ({ b in b.map(b.choice(groups: b.colon(1, 1, "x", b.int()), wildcard(&b))) }, [("x", "s")], true),
    /// [seq-after-cut]: the absorbed alternative gives back its picks: `{("a": int, "b": int) // * tstr => any}`.
    ({ b in b.map(b.choice(groups: b.sequence(b.colon(1, 1, "a", b.int()), b.colon(1, 1, "b", b.int())), wildcard(&b))) }, [("a", 1), ("b", "x")], true),
    /// [opt-entry-cut]: `?` does not absorb a cut failure: `{? "a": int, * tstr => any}`.
    ({ b in b.map(b.sequence(b.colon(0, 1, "a", b.int()), wildcard(&b))) }, [("a", "x")], false),
    /// [opt-group-cut]: `{? ("a": int), * tstr => any}`, as the row above (Appendix C's substitution).
    ({ b in b.map(b.sequence(b.repetition(0, 1, b.colon(1, 1, "a", b.int())), wildcard(&b))) }, [("a", "x")], false),
    /// [opt-named-cut]: `g = ("a": int)`, `{? g, * tstr => any}`.
    ({ b in b.map(b.sequence(b.repetition(0, 1, b.ref(group: b.colon(1, 1, "a", b.int()))), wildcard(&b))) }, [("a", "x")], false),
    /// [rep-group-cut]: `{* ("a": int), * tstr => any}`.
    ({ b in b.map(b.sequence(b.repetition(0, -1, b.colon(1, 1, "a", b.int())), wildcard(&b))) }, [("a", "x")], false),
    /// [opt-pair-cut]: `{? (alg: int, key: bstr), * tstr => any}`.
    (
      { b in
        let pair = b.sequence(b.colon(1, 1, "alg", b.int()), b.colon(1, 1, "key", b.bstr()))
        return b.map(b.sequence(b.repetition(0, 1, pair), wildcard(&b)))
      }, [("alg", "none"), ("key", .bytes(Data([1])))], false
    ),
    /// [cut-in-rep-alt]: the `//` inside the repetition absorbs: `{* ("a": int // tstr => any)}`.
    ({ b in b.map(b.repetition(0, -1, b.choice(groups: b.colon(1, 1, "a", b.int()), b.entry(1, 1, b.tstr(), b.any())))) }, [("a", "x")], true),
    /// [opt-alt-cut3]: not every alternative cut, so the choice fails and `?` absorbs: `{? ("b": int // "a": int), …}`.
    (
      { b in
        b.map(b.sequence(b.repetition(0, 1, b.choice(groups: b.colon(1, 1, "b", b.int()), b.colon(1, 1, "a", b.int()))), wildcard(&b)))
      }, [("a", "x")], true
    ),
    /// [opt-alt-cut4]: the same with the alternatives the other way round.
    (
      { b in
        b.map(b.sequence(b.repetition(0, 1, b.choice(groups: b.colon(1, 1, "a", b.int()), b.colon(1, 1, "b", b.int()))), wildcard(&b)))
      }, [("a", "x")], true
    ),
    /// [opt-alt-cut2]: every alternative cut, so the choice cuts: `{? ("a": int // "a": tstr), * tstr => any}`.
    (
      { b in
        b.map(b.sequence(b.repetition(0, 1, b.choice(groups: b.colon(1, 1, "a", b.int()), b.colon(1, 1, "a", b.tstr()))), wildcard(&b)))
      }, [("a", .bytes(Data([1])))], false
    ),
    /// [alt-cut-last]: an inner choice that fails plainly, then the wildcard.
    (
      { b in
        b.map(b.choice(groups: b.choice(groups: b.colon(1, 1, "b", b.int()), b.colon(1, 1, "a", b.int())), wildcard(&b)))
      }, [("a", "x")], true
    ),
    /// [map-cutchoice3]: no cut; the zero-width first alternative locks in and `"a"` is left over.
    ({ b in b.map(b.choice(groups: b.entry(0, 1, b.text("a"), b.int()), wildcard(&b))) }, [("a", "x")], false),
    /// [map-partial]: a failed iteration takes nothing: `{* (x: int, y: int)}`.
    ({ b in b.map(b.repetition(0, -1, b.sequence(b.colon(1, 1, "x", b.int()), b.colon(1, 1, "y", b.int())))) }, [("x", 1)], false),
    /// [map-lit-after-wild]: the wildcard takes `"a"` first: `{* tstr => any, ? "a": int}`.
    ({ b in b.map(b.sequence(wildcard(&b), b.colon(0, 1, "a", b.int()))) }, [("a", 1)], true),
    /// [pick-order], Q3: `tstr` takes `"a"` first in key order, so `"a" => int` finds nothing.
    ({ b in b.map(b.sequence(b.entry(1, 1, b.tstr(), b.int()), b.entry(1, 1, b.text("a"), b.int())), keyOrder: true) }, [("a", 1), ("b", 2)], false),
    /// [full-cut-wild]: key order examines `"a"` first, and it cuts.
    ({ b in b.map(b.sequence(b.entry(1, 1, b.tstr(), cut: true, b.int()), wildcard(&b)), keyOrder: true) }, [("a", "x"), ("b", 1)], false),
    /// [map-enough2]: key order, no cut: `{1*1 tstr => int, * tstr => tstr}`.
    ({ b in b.map(b.sequence(b.entry(1, 1, b.tstr(), b.int()), b.entry(0, -1, b.tstr(), b.tstr())), keyOrder: true) }, [("b", "x"), ("a", 1)], true),
    /// [map-order2]: key order gives `3: 5` to the first entry: `{int => int, int => 6}`.
    ({ b in b.map(b.sequence(b.entry(1, 1, b.int(), b.int()), b.entry(1, 1, b.int(), b.integer(6))), keyOrder: true) }, [(4, 6), (3, 5)], true),
    /// [zw-plus-map]: a zero-width iteration satisfies `+`: `{+ (? x: int)}`.
    ({ b in b.map(b.repetition(1, -1, b.colon(0, 1, "x", b.int()))) }, [], true),
    /// §3.5.4: `{? "a": int}` on its own.
    ({ b in b.map(b.colon(0, 1, "a", b.int())) }, [("a", "x")], false),
    /// §3.5.3: "If anything remains unpicked, the map does not match".
    ({ b in b.map(b.colon(1, 1, "a", b.int())) }, [("a", 1), ("b", 2)], false),
    /// A required literal key that is missing.
    ({ b in b.map(b.colon(1, 1, "a", b.int())) }, [("b", 1)], false),
    /// `2*3 "a" => int` can take at most the one member with that key.
    ({ b in b.map(b.entry(2, 3, b.text("a"), b.int())) }, [("a", 1)], false),
    /// Appendix C, `grpent`: a keyless entry takes no member.
    ({ b in b.map(b.entry(1, 1, b.int())) }, [], false),
    /// An optional keyless entry takes nothing.
    ({ b in b.map(b.entry(0, 1, b.int())) }, [], true),
    /// RFC 8610 §3.9: `{* $$undefined}` matches the empty map.
    ({ b in b.map(b.repetition(0, -1, b.group(.never))) }, [], true),
    /// Design §6.2: an empty group choice, which an undefined `$$x` is, fails without a cut, so `?` absorbs it.
    ({ b in b.map(b.sequence(b.repetition(0, 1, b.group(.choice(0..<0))), wildcard(&b))) }, [("a", 1)], true),
    /// A map type matches only a map.
    ({ b in b.map(b.sequence()) }, [], true),
    /// A named group in a map is its body: `g = (a: int, b: tstr)`, `{g}`.
    ({ b in b.map(b.ref(group: b.sequence(b.colon(1, 1, "a", b.int()), b.colon(1, 1, "b", b.tstr())))) }, [("b", "x"), ("a", 1)], true),
    /// Nested maps: `{"a" => {"b" => int}}`.
    ({ b in b.map(b.entry(1, 1, b.text("a"), b.map(b.entry(1, 1, b.text("b"), b.int())))) }, [("a", cborMap([("b", 1)]))], true),
    /// The inner map's leftover fails the outer entry.
    ({ b in b.map(b.entry(1, 1, b.text("a"), b.map(b.entry(1, 1, b.text("b"), b.int())))) }, [("a", cborMap([("b", 1), ("c", 2)]))], false),
    /// Integer literal keys: `{1 => tstr, ? 2 => int}`.
    ({ b in b.map(b.sequence(b.entry(1, 1, b.integer(1), b.tstr()), b.entry(0, 1, b.integer(2), b.int()))) }, [(2, 5), (1, "x")], true),
    /// A literal key matches by value: -0.0 is the key 0.0.
    ({ b in b.map(b.entry(1, 1, b.number(0.0), b.int())) }, [(.double(-0.0), 1)], true),
    /// A literal key does not match a float of another value.
    ({ b in b.map(b.entry(1, 1, b.number(1.5), b.int())) }, [(.double(1.25), 1)], false),
  ]

  @Test(arguments: maps)
  func mapsPickAndCut(schema: IRSchema, members: [(CBORValue, CBORValue)], expected: Bool) {
    // Design §6.4.3: the verdict does not depend on the wire order.
    #expect(Self.verdict(schema, cborMap(members)) == expected)
    #expect(Self.verdict(schema, cborMap(members.reversed())) == expected)
  }

  /// Design §6.4.4: maps of more than 8 members find literal keys through an index, smaller ones by a scan.
  @Test(arguments: [4, 8, 9, 100])
  func literalKeysFindTheirMemberInMapsOfAnySize(count: Int) {
    var build = IRBuilder()
    let group = build.sequence(build.entry(1, 1, build.text("k3"), build.int()), build.entry(0, -1, build.tstr(), build.tstr()))
    let root = build.map(group)
    var members = (0..<count).map { (CBORValue.text("k\($0)"), CBORValue.text("v")) }
    #expect(!build.matches(cborMap(members), root))
    members[3].1 = 3
    #expect(build.matches(cborMap(members), root))
    members.append((1, "v"))
    #expect(!build.matches(cborMap(members), root))
  }

  /// Design §6.3: the three map results, `ok`, `fail` and `cutFail`, of a map group.
  @Test func mapGroupsHaveThreeResults() throws {
    var build = IRBuilder()
    let cut = build.colon(1, 1, "a", build.int())
    let plain = build.entry(1, 1, build.text("a"), build.int())
    let members = cborMap([("a", "x")])
    var machine = Machine(program: build.program, options: CDDLValidationOptions())
    #expect(try machine.mapResult(members, cut) == 2)
    machine = Machine(program: build.program, options: CDDLValidationOptions())
    #expect(try machine.mapResult(members, plain) == 0)
    machine = Machine(program: build.program, options: CDDLValidationOptions())
    #expect(try machine.mapResult(cborMap([("a", 1), ("b", 2)]), plain) == 1)
  }

  // MARK: Mismatches (design §6.8)

  /// The failure that reached deepest is reported, with the rule and span of the innermost node outside the prelude.
  @Test func theDeepestFailureIsReported() {
    var build = IRBuilder()
    build.at(line: 2, rule: "inner")
    let inner = build.array(build.sequence(build.entry(build.int()), build.entry(build.tstr())))
    build.at(line: 3, rule: "outer")
    let outer = build.array(build.sequence(build.entry(build.int()), build.entry(build.ref(inner))))
    do throws(CDDLValidationError) {
      _ = try build.validate([1, [2, 3]], outer)
    } catch .mismatch(let mismatch) {
      #expect(mismatch.path == CDDLPath(components: [.index(1), .index(1)]))
      #expect(mismatch.rule == "inner")
      #expect(mismatch.span.line == 2)
    } catch {
      Issue.record("\(error)")
    }
  }

  static func mismatch(_ value: CBORValue, _ schema: IRSchema) -> CDDLMismatch? {
    var build = IRBuilder()
    let root = schema(&build)
    do throws(CDDLValidationError) {
      _ = try build.validate(value, root)
      return nil
    } catch .mismatch(let mismatch) {
      return mismatch
    } catch {
      return nil
    }
  }

  static let paths: [(CBORValue, IRSchema, [CDDLPath.Component])] = [
    /// Design §6.8: a leaf that does not match.
    (["a": "x"], { b in b.map(b.colon(1, 1, "a", b.int())) }, [.member("a")]),
    /// A member that no entry takes is reported at its key.
    (["a": 1, "b": 2], { b in b.map(b.colon(1, 1, "a", b.int())) }, [.memberKey("b")]),
    /// An element that no entry takes.
    ([1, 2], { b in b.array(b.entry(b.int())) }, [.index(1)]),
    /// A missing element is reported at the array.
    ([], { b in b.array(b.entry(b.int())) }, []),
    /// The content of a tag.
    (.tagged(1, "x"), { b in b.tag(.value(1), b.int()) }, [.tagContent(1)]),
    /// Design §6.1, §6.8: a failure on an interned length is reported at the string it came from.
    (["k": .bytes(Data([1]))], { b in b.map(b.entry(1, 1, b.tstr(), b.control(.size, b.bstr(), b.integer(4)))) }, [.member("k")]),
    /// Inside a `.cbor` payload: the path goes through what the control decoded.
    ([.bytes(Data([0x81, 0x61, 0x61]))], { b in b.array(b.entry(b.control(.cbor, b.bstr(), b.array(b.entry(b.int()))))) }, [.index(0), .decoded, .index(0)]),
  ]

  @Test(arguments: paths)
  func mismatchesPointAtTheItem(value: CBORValue, schema: IRSchema, path: [CDDLPath.Component]) throws {
    let found = Self.mismatch(value, schema)
    let mismatch = try #require(found)
    #expect(mismatch.path == CDDLPath(components: path))
  }

  /// Design §6.8: a failure inside a prelude rule points at the use of that rule.
  @Test func preludeFailuresPointAtTheirUse() throws {
    let found = Self.mismatch(["x"]) { b in
      b.inPrelude()
      let uint = b.ref(b.type(.majors(1)))
      b.at(line: 9, rule: "use")
      return b.array(b.entry(uint))
    }
    let mismatch = try #require(found)
    #expect(mismatch.rule == "use")
    #expect(mismatch.span.line == 9)
    #expect(mismatch.path == CDDLPath(components: [.index(0)]))
  }

  // MARK: Rules (design §4.2)

  @Test func validationLooksUpTheRule() throws {
    var build = IRBuilder()
    let root = build.int()
    var program = build.program
    program.typeRules = ["root": root, "group": root, "generic": root]
    program.groupRules = ["group"]
    program.genericRules = ["generic"]
    let schema = SchemaStorage(program: program)
    let options = CDDLValidationOptions()
    #expect(throws: CDDLValidationError.noRoot) { try runValidation(schema, value: 1, rule: nil, options: options) }
    #expect(try runValidation(schema, value: 1, rule: "root", options: options) == CDDLMatch(rule: "root"))
    for rule in ["missing", "group", "generic"] {
      #expect(throws: CDDLValidationError.unknownRule(rule)) { try runValidation(schema, value: 1, rule: rule, options: options) }
    }
    #expect(try build.validate(1, root) == CDDLMatch(rule: "root"))
    #expect(throws: CDDLValidationError.self) { try build.validate("x", root) }
  }

  // MARK: Steps (design §6.5, §6.13)

  static let stepCounts: [(IRSchema, CBORValue, Int)] = [
    /// Design §6.13: flattening one item and one leaf frame.
    ({ b in b.int() }, 1, 2),
    /// Two items, then the array, its entry, the element, the entry again, the array again.
    ({ b in b.array(b.entry(b.int())) }, [1], 7),
    /// A choice resumes after each alternative: choice, tstr, choice, int, choice.
    ({ b in b.choice(b.tstr(), b.int()) }, 1, 6),
    /// A map of one member: 3 items, a step for its flags, the map, the entry, comparing the key with the literal,
    /// the value, the entry, the map.
    ({ b in b.map(b.entry(1, 1, b.text("a"), b.int())) }, ["a": 1], 10),
  ]

  @Test(arguments: stepCounts)
  func eachResumptionIsAStep(schema: IRSchema, value: CBORValue, steps: Int) throws {
    var build = IRBuilder()
    let root = schema(&build)
    let run = try build.run(value, root)
    #expect(run.matched)
    #expect(run.steps == steps)
    #expect(throws: CDDLValidationError.limitExceeded(.steps)) {
      try build.run(value, root, options: CDDLValidationOptions(maxSteps: steps - 1))
    }
  }
}
