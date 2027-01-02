import CBOR
import Foundation
import Testing

@testable import CDDL

/// An unbounded occurrence, as ``GroupNode/entry(key:cut:value:min:max:)`` holds it.
private let inf: Int32 = -1

/// One verdict to check: a program built by code, the type to match, an instance, and the rule that decides it. The
/// reference (design §6.3) and the machine (§6.5) run the same rows.
struct MatchCase: Sendable, CustomTestStringConvertible {
  let name: String
  /// The RFC or design section that decides ``matches``.
  let rule: String
  let program: Program
  let root: TypeID
  let instance: CBORValue
  let matches: Bool

  init(_ name: String, _ instance: CBORValue, _ matches: Bool, _ rule: String, _ build: (inout Program) -> TypeID) {
    var program = Program(rule: name)
    root = build(&program)
    self.name = name
    self.rule = rule
    self.program = program
    self.instance = instance
    self.matches = matches
  }

  var testDescription: String { name }
}

/// Building IR by code, as lowering would (design §5.7): every node in one rule and outside any source span. Each
/// accessor adds a node, so a shared subtree is one ID used twice.
extension Program {
  init(rule: String) {
    self.init()
    ruleNames = [rule]
  }

  mutating func type(_ node: TypeNode) -> TypeID { addType(node, Origin(span: -1, rule: 0)) }
  mutating func group(_ node: GroupNode) -> GroupID { addGroup(node, Origin(span: -1, rule: 0)) }

  /// `#`.
  var any: TypeID { mutating get { type(.any) } }
  /// `int`: major types 0 and 1 (RFC 8610 Appendix D).
  var int: TypeID { mutating get { type(.majors(0b11)) } }
  /// `bstr`: major type 2.
  var bstr: TypeID { mutating get { type(.majors(1 << 2)) } }
  /// `tstr`: major type 3.
  var tstr: TypeID { mutating get { type(.majors(1 << 3)) } }

  mutating func lit(_ text: String) -> TypeID {
    strings.append(Array(text.utf8))
    return type(.text(Int32(strings.count - 1)))
  }

  mutating func lit(_ n: Int64) -> TypeID { type(.integers(IntegerSet(Int65(n)))) }
  mutating func typeChoice(_ alternatives: [TypeID]) -> TypeID { type(.choice(addList(alternatives))) }
  mutating func array(_ g: GroupID) -> TypeID { type(.array(g)) }

  /// `{ g }`. ``Program/keyOrderNeeded`` stays false: the static checks set it (design §5.8), so the machine must
  /// run them on these programs to see the flag lowering would give it, and the reference ignores it.
  mutating func map(_ g: GroupID) -> TypeID { type(.map(g)) }

  /// `min*max key => value`, or `key ^ => value` with `cut`; keyless when `key` is nil.
  mutating func entry(_ key: TypeID?, _ value: TypeID, cut: Bool = false, _ min: Int32 = 1, _ max: Int32 = 1) -> GroupID {
    group(.entry(key: key, cut: cut, value: value, min: min, max: max))
  }

  /// `min*max "key": value`: a literal text key with the cut that `:` implies (RFC 8610 §3.5.4).
  mutating func cut(_ key: String, _ value: TypeID, _ min: Int32 = 1, _ max: Int32 = 1) -> GroupID {
    entry(lit(key), value, cut: true, min, max)
  }

  /// `* tstr => any`.
  var wild: GroupID { mutating get { entry(tstr, any, 0, inf) } }

  mutating func seq(_ groups: [GroupID]) -> GroupID { group(.sequence(addList(groups))) }
  mutating func choice(_ groups: [GroupID]) -> GroupID { group(.choice(addList(groups))) }
  mutating func rep(_ min: Int32, _ max: Int32, _ body: GroupID) -> GroupID { group(.repetition(min: min, max: max, body: body)) }
  /// A named group: `g` where `g = (body)`.
  mutating func named(_ body: GroupID) -> GroupID { group(.ref(body)) }

  /// `target .op controller` (RFC 8610 §3.8).
  mutating func control(_ op: Control.Operator, _ target: TypeID, _ controller: TypeID) -> TypeID {
    controls.append(Control(op: op, target: target, controller: controller))
    return type(.control(Int32(controls.count - 1)))
  }
}

private let h01 = CBORValue.bytes(Data([0x01]))

enum MapCases {
  /// Design §6.3's table, one row per schema and wire order. Ruby and Rust verdicts are in the design and in
  /// Differential/manifest.tsv; here only ours. They are the oracles' verdicts on the schema as written there: the IR
  /// has no trace of an explicit `1*1`, on which Rust's verdict depends (boundedcut2, full-cut-wild), so CDDL written
  /// back from a program here is no faithful oracle input.
  static let table: [MatchCase] = [
    /// `*a a` never matches: the repetition is greedy and never gives back.
    MatchCase("star-then-one", [1, 2], false, "RFC 8610 Appendix A") { p in
      p.array(p.seq([p.entry(nil, p.int, 0, inf), p.entry(nil, p.int)]))
    },
    /// The first alternative of `//` that succeeds locks in, though a later one would let the rest match.
    MatchCase("choice-locks-in", [1, 2, "s"], false, "RFC 8610 Appendix A") { p in
      p.array(p.seq([p.choice([p.entry(nil, p.int), p.seq([p.entry(nil, p.int), p.entry(nil, p.int)])]), p.entry(nil, p.tstr)]))
    },
    /// Without a cut, the wildcard takes the member whose value fails the first entry.
    MatchCase("optional-key", ["optional-key": "nonsense"], true, "RFC 8610 §3.5.4 (\"does match\")") { p in
      p.map(p.seq([p.entry(p.lit("optional-key"), p.int, 0, 1), p.wild]))
    },
    /// With `^ =>`, or `:`, which lowers alike, the key locks the member in and its value fails the map.
    MatchCase("optional-key-cut", ["optional-key": "nonsense"], false, "RFC 8610 §3.5.4") { p in
      p.map(p.seq([p.cut("optional-key", p.int, 0, 1), p.wild]))
    },
    /// A value mismatch leaves the member to later entries.
    MatchCase("twostar", ["a": 1, "b": "x"], true, "RFC 8610 §3.5.4 (\"does match\"), design §6.2") { p in
      p.map(p.seq([p.entry(p.tstr, p.int, 0, inf), p.entry(p.tstr, p.tstr, 0, inf)]))
    },
    /// `* tstr => int` passes over "a", whose value fails, and takes "b" after it; "a" stays for the second entry.
    MatchCase("twostar-rev", ["a": "x", "b": 1], true, "RFC 8610 §3.5.4 (\"does match\"), design §6.2") { p in
      p.map(p.seq([p.entry(p.tstr, p.int, 0, inf), p.entry(p.tstr, p.tstr, 0, inf)]))
    },
    /// RFC 9052 §3.1 `{ ? 4 => bstr, * label => values }`: a text kid falls to the wildcard (COSE x509 signed-01).
    MatchCase("rfc9052-kid", [4: "Alice Lovelace"], true, "RFC 8610 §3.5.4 (\"does match\")") { p in
      p.map(p.seq([p.entry(p.lit(4), p.bstr, 0, 1), p.entry(p.typeChoice([p.int, p.tstr]), p.any, 0, inf)]))
    },
    /// A full cut entry picks nothing more, so it never examines "b".
    MatchCase("boundedcut2", ["a": 1, "b": "x"], true, "design §6.4.2, DT-21") { p in
      p.map(p.seq([p.entry(p.tstr, p.int, cut: true), p.entry(p.tstr, p.tstr, 0, inf)]))
    },
    /// `* (tstr ^ => int)` is `* tstr ^ => int` (App. C substitution).
    MatchCase("rep-cut-paren", ["a": 1, "b": 2], true, "RFC 8610 Appendix C, DT-21") { p in
      p.map(p.rep(0, inf, p.entry(p.tstr, p.int, cut: true)))
    },
    /// `+ (tstr ^ => int)`.
    MatchCase("plus-cut", ["a": 1, "b": 2], true, "RFC 8610 Appendix C, DT-21") { p in
      p.map(p.rep(1, inf, p.entry(p.tstr, p.int, cut: true)))
    },
    /// `2*2 (tstr ^ => int)`.
    MatchCase("rep22-cut", ["a": 1, "b": 2], true, "RFC 8610 Appendix C, DT-21") { p in
      p.map(p.rep(2, 2, p.entry(p.tstr, p.int, cut: true)))
    },
    /// `E, E` is `2*2 (E)`.
    MatchCase("two-cuts", ["a": 1, "b": 2], true, "RFC 8610 Appendix C, DT-21") { p in
      p.map(p.seq([p.entry(p.tstr, p.int, cut: true), p.entry(p.tstr, p.int, cut: true)]))
    },
    /// The second iteration examines "b" by its key and cut-fails on its value.
    MatchCase("rep-cut-fail", ["a": 1, "b": "x"], false, "RFC 8610 §3.5.4, DT-21") { p in
      p.map(p.rep(0, inf, p.entry(p.tstr, p.int, cut: true)))
    },
    /// `//` absorbs the cut failure of `kind: "a"`: the discriminated-union idiom.
    MatchCase("disc-union", ["kind": "b", "y": 1], true, "design §6.4.2, DT-20 (Q1)") { p in
      p.map(p.choice([p.seq([p.cut("kind", p.lit("a")), p.cut("x", p.int)]), p.seq([p.cut("kind", p.lit("b")), p.cut("y", p.int)])]))
    },
    /// `//` absorbs it before a wildcard alternative.
    MatchCase("cut-alt-wild", ["x": "s"], true, "design §6.4.2, DT-20 (Q1)") { p in
      p.map(p.choice([p.cut("x", p.int), p.wild]))
    },
    /// `//` absorbs the cut failure of "b", and the wildcard takes what is left. The verdict is the same whether or
    /// not the failed alternative gives back its pick of "a"; cut-passed-alt is the row that needs the undo.
    MatchCase("seq-after-cut", ["a": 1, "b": "x"], true, "design §6.4.2, DT-20 (Q1)") { p in
      p.map(p.choice([p.seq([p.cut("a", p.int), p.cut("b", p.int)]), p.wild]))
    },
    /// The first alternative fails on the absent "x" and gives back "kind" for the second.
    MatchCase("cut-passed-alt", ["kind": "a", "y": 1], true, "RFC 8610 Appendix A, design §6.4.2 (undo)") { p in
      p.map(p.choice([p.seq([p.cut("kind", p.lit("a")), p.cut("x", p.int)]), p.seq([p.cut("kind", p.lit("a")), p.cut("y", p.int)])]))
    },
    /// `?` does not absorb a cut failure: §3.5.4's own example.
    MatchCase("opt-entry-cut", ["a": "x"], false, "RFC 8610 §3.5.4, DT-20") { p in
      p.map(p.seq([p.cut("a", p.int, 0, 1), p.wild]))
    },
    /// `? ("a": int)` is `? "a": int`.
    MatchCase("opt-group-cut", ["a": "x"], false, "RFC 8610 Appendix C, DT-20") { p in
      p.map(p.seq([p.rep(0, 1, p.cut("a", p.int)), p.wild]))
    },
    /// `? g` with `g = ("a": int)` is `? ("a": int)`.
    MatchCase("opt-named-cut", ["a": "x"], false, "RFC 8610 Appendix C, DT-20") { p in
      p.map(p.seq([p.rep(0, 1, p.named(p.cut("a", p.int))), p.wild]))
    },
    /// `* ("a": int)` cut-fails like `? "a": int`.
    MatchCase("rep-group-cut", ["a": "x"], false, "RFC 8610 Appendix C, DT-20") { p in
      p.map(p.seq([p.rep(0, inf, p.cut("a", p.int)), p.wild]))
    },
    /// The cut failure of `alg` passes through the sequence and `?`.
    MatchCase("opt-pair-cut", ["alg": "none", "key": h01], false, "RFC 8610 Appendix C, DT-20") { p in
      p.map(p.seq([p.rep(0, 1, p.seq([p.cut("alg", p.int), p.cut("key", p.bstr)])), p.wild]))
    },
    /// The `//` inside the repetition absorbs it.
    MatchCase("cut-in-rep-alt", ["a": "x"], true, "design §6.4.2, DT-20 (Q1)") { p in
      p.map(p.rep(0, inf, p.choice([p.cut("a", p.int), p.entry(p.tstr, p.any)])))
    },
    /// `"a"` cut-fails and `"b"` fails, so the choice fails, and `?` takes that.
    MatchCase("opt-alt-cut4", ["a": "x"], true, "design §6.4.2, DT-20 (Q1)") { p in
      p.map(p.seq([p.rep(0, 1, p.choice([p.cut("a", p.int), p.cut("b", p.int)])), p.wild]))
    },
    /// The same with the alternatives the other way round: the verdict does not depend on their order.
    MatchCase("opt-alt-cut3", ["a": "x"], true, "design §6.4.2, DT-20 (Q1)") { p in
      p.map(p.seq([p.rep(0, 1, p.choice([p.cut("b", p.int), p.cut("a", p.int)])), p.wild]))
    },
    /// Every alternative cut-fails, so the choice does.
    MatchCase("opt-alt-cut2", ["a": h01], false, "design §6.4.2, DT-20 (Q1)") { p in
      p.map(p.seq([p.rep(0, 1, p.choice([p.cut("a", p.int), p.cut("a", p.tstr)])), p.wild]))
    },
    /// No cut: the zero-width first alternative succeeds and locks in, and "a" stays unpicked.
    MatchCase("map-cutchoice3", ["a": "x"], false, "RFC 8610 Appendix A") { p in
      p.map(p.choice([p.entry(p.lit("a"), p.int, 0, 1), p.wild]))
    },
    /// A failed iteration consumes nothing, so "x" stays unpicked.
    MatchCase("map-partial", ["x": 1], false, "design §6.2, RFC 8610 §3.5.3") { p in
      p.map(p.rep(0, inf, p.seq([p.cut("x", p.int), p.cut("y", p.int)])))
    },
    /// The wildcard picked "a" first, and `? "a": int` takes nothing.
    MatchCase("map-lit-after-wild", ["a": 1], true, "RFC 8610 §3.5.3") { p in
      p.map(p.seq([p.wild, p.cut("a", p.int, 0, 1)]))
    },
    /// In key order `tstr => int` takes "a" from `"a" => int`; App. C's ordering would match (Q3, appendix B).
    MatchCase("pick-order", ["a": 1, "b": 2], false, "design §6.4.3, DT-18 (Q3)") { p in
      p.map(p.seq([p.entry(p.tstr, p.int), p.entry(p.lit("a"), p.int)]))
    },
    /// The same in the other wire order.
    MatchCase("pick-order2", ["b": 2, "a": 1], false, "design §6.4.3, DT-18 (Q3)") { p in
      p.map(p.seq([p.entry(p.tstr, p.int), p.entry(p.lit("a"), p.int)]))
    },
    /// Key order examines "a" first, and its value cut-fails.
    MatchCase("full-cut-wild", ["a": "x", "b": 1], false, "design §6.4.3, DT-18, DT-21") { p in
      p.map(p.seq([p.entry(p.tstr, p.int, cut: true), p.wild]))
    },
    /// The same in the other wire order.
    MatchCase("full-cut-wild2", ["b": 1, "a": "x"], false, "design §6.4.3, DT-18, DT-21") { p in
      p.map(p.seq([p.entry(p.tstr, p.int, cut: true), p.wild]))
    },
    /// Key order without a cut: `1*1 tstr => int` takes "a" whichever member comes first on the wire.
    MatchCase("map-enough2", ["b": "x", "a": 1], true, "design §6.4.3, DT-18") { p in
      p.map(p.seq([p.entry(p.tstr, p.int), p.entry(p.tstr, p.tstr, 0, inf)]))
    },
    /// §3.5.3's `do-not-do-this`: key order gives 3: 5 to the first entry and 4: 6 to the second.
    MatchCase("map-order2", [4: 6, 3: 5], true, "RFC 8610 §3.5.3, design §6.4.3, DT-18") { p in
      p.map(p.seq([p.entry(p.int, p.int), p.entry(p.int, p.lit(6))]))
    },
    /// A zero-width iteration satisfies `+`.
    MatchCase("zw-plus-map", [:], true, "design §6.2, RFC 8610 Appendix C") { p in
      p.map(p.rep(1, inf, p.cut("x", p.int, 0, 1)))
    },
    /// `[+ (? int), tstr]`: a zero-width iteration satisfies `+` in an array too.
    MatchCase("zw-plus-array", ["s"], true, "design §6.2, RFC 8610 Appendix C") { p in
      p.array(p.seq([p.rep(1, inf, p.entry(nil, p.int, 0, 1)), p.entry(nil, p.tstr)]))
    },
    /// `{ b: int, a: int }`: in a map the order of the entries is not relevant, so "b" takes its member though "a"
    /// comes first in key order.
    MatchCase("struct-out-of-key-order", ["a": 1, "b": 2], true, "RFC 8610 §2.1, §3.5.3") { p in
      p.map(p.seq([p.cut("b", p.int), p.cut("a", p.int)]))
    },
    /// `{ ? "a" => {"x": int}, * tstr => any }`: the inner map's cut failure is a plain value mismatch for the outer
    /// entry, which has no cut, so the wildcard takes "a".
    MatchCase("nested-cut-stays", ["a": ["x": "s"]], true, "design §6.2 (cutFail never leaves its map), RFC 8610 §3.5.4") { p in
      p.map(p.seq([p.entry(p.lit("a"), p.map(p.cut("x", p.int)), 0, 1), p.wild]))
    },
    /// `t = [* t]`: sound recursion, and `"x"` is no array.
    MatchCase("rec-array", [["x"]], false, "RFC 8610 Appendix C") { p in
      let reference = p.type(.never)
      let t = p.array(p.entry(nil, reference, 0, inf))
      p.types[Int(reference)] = .ref(t)
      return t
    },
    /// `{ int }`: a keyless entry matches no member.
    MatchCase("map-keyless", [1: 1], false, "RFC 8610 Appendix C grpent, DT-19") { p in
      p.map(p.entry(nil, p.int))
    },
    /// An undefined `$$socket` is the empty group choice, so `* $$socket` takes no member.
    MatchCase("map-empty-socket", ["a": 1], true, "RFC 8610 §3.9, design §6.2") { p in
      p.map(p.seq([p.rep(0, inf, p.group(.never)), p.wild]))
    },
    /// `* (//)`, the empty group choice, fails plainly, so the repetition takes no member.
    MatchCase("map-empty-choice", ["a": 1], true, "RFC 8610 §3.9, design §6.2") { p in
      p.map(p.seq([p.rep(0, inf, p.choice([])), p.wild]))
    },
  ]

  /// The 32 cases of the toy reference that settled the revised cut rule (`final/ref/main.swift`, design §1.1), each
  /// checked in both wire orders there as here. Its helpers map to the builder: `e` is ``Program/entry``, `c` is
  /// ``Program/cut``, `wild` is ``Program/wild``.
  static let toy: [MatchCase] = [
    /// §3.5.4 without a cut.
    MatchCase("3.5.4 no cut", ["optional-key": "nonsense"], true, "RFC 8610 §3.5.4") { p in
      p.map(p.seq([p.entry(p.lit("optional-key"), p.int, 0, 1), p.wild]))
    },
    /// §3.5.4 with a cut.
    MatchCase("3.5.4 cut", ["optional-key": "nonsense"], false, "RFC 8610 §3.5.4") { p in
      p.map(p.seq([p.cut("optional-key", p.int, 0, 1), p.wild]))
    },
    /// Two wildcards without cuts.
    MatchCase("twostar", ["a": 1, "b": "x"], true, "RFC 8610 §3.5.4") { p in
      p.map(p.seq([p.entry(p.tstr, p.int, 0, inf), p.entry(p.tstr, p.tstr, 0, inf)]))
    },
    /// A full cut entry stops.
    MatchCase("boundedcut2", ["a": 1, "b": "x"], true, "DT-21") { p in
      p.map(p.seq([p.entry(p.tstr, p.int, cut: true), p.entry(p.tstr, p.tstr, 0, inf)]))
    },
    /// `//` absorbs a cut failure.
    MatchCase("disc-union", ["kind": "b", "y": 1], true, "DT-20") { p in
      p.map(p.choice([p.seq([p.cut("kind", p.lit("a")), p.cut("x", p.int)]), p.seq([p.cut("kind", p.lit("b")), p.cut("y", p.int)])]))
    },
    /// `//` absorbs it before a wildcard.
    MatchCase("cut-alt-wild", ["x": "s"], true, "DT-20") { p in
      p.map(p.choice([p.cut("x", p.int), p.wild]))
    },
    /// An optional cut entry alone.
    MatchCase("? cut alone", ["a": "x"], false, "RFC 8610 §3.5.4") { p in
      p.map(p.cut("a", p.int, 0, 1))
    },
    /// The zero-width first alternative locks in.
    MatchCase("map-cutchoice3", ["a": "x"], false, "RFC 8610 Appendix A") { p in
      p.map(p.choice([p.entry(p.lit("a"), p.int, 0, 1), p.wild]))
    },
    /// A failed iteration consumes nothing.
    MatchCase("map-partial", ["x": 1], false, "design §6.2") { p in
      p.map(p.rep(0, inf, p.seq([p.cut("x", p.int), p.cut("y", p.int)])))
    },
    /// The wildcard picks first.
    MatchCase("lit-after-wild", ["a": 1], true, "RFC 8610 §3.5.3") { p in
      p.map(p.seq([p.wild, p.cut("a", p.int, 0, 1)]))
    },
    /// Key order gives "a" to `tstr => int`.
    MatchCase("pick-order", ["a": 1, "b": 2], false, "DT-18") { p in
      p.map(p.seq([p.entry(p.tstr, p.int), p.entry(p.lit("a"), p.int)]))
    },
    /// Key order without a cut.
    MatchCase("map-enough2", ["b": "x", "a": 1], true, "DT-18") { p in
      p.map(p.seq([p.entry(p.tstr, p.int), p.entry(p.tstr, p.tstr, 0, inf)]))
    },
    /// Key order gives 3: 5 to the first entry.
    MatchCase("map-order2", [4: 6, 3: 5], true, "DT-18") { p in
      p.map(p.seq([p.entry(p.int, p.int), p.entry(p.int, p.lit(6))]))
    },
    /// A zero-width iteration satisfies `+`.
    MatchCase("zw-plus", [:], true, "design §6.2") { p in
      p.map(p.rep(1, inf, p.cut("x", p.int, 0, 1)))
    },
    /// `* (tstr ^ => int)`.
    MatchCase("rep-cut-paren", ["a": 1, "b": 2], true, "RFC 8610 Appendix C") { p in
      p.map(p.rep(0, inf, p.entry(p.tstr, p.int, cut: true)))
    },
    /// `* tstr ^ => int`.
    MatchCase("rep-cut-entry", ["a": 1, "b": 2], true, "DT-21") { p in
      p.map(p.entry(p.tstr, p.int, cut: true, 0, inf))
    },
    /// `tstr ^ => int, tstr ^ => int`.
    MatchCase("two-cuts", ["a": 1, "b": 2], true, "RFC 8610 Appendix C") { p in
      p.map(p.seq([p.entry(p.tstr, p.int, cut: true), p.entry(p.tstr, p.int, cut: true)]))
    },
    /// `2*2 (tstr ^ => int)`.
    MatchCase("rep22-cut", ["a": 1, "b": 2], true, "RFC 8610 Appendix C") { p in
      p.map(p.rep(2, 2, p.entry(p.tstr, p.int, cut: true)))
    },
    /// The second iteration cut-fails.
    MatchCase("rep-cut-fail", ["a": 1, "b": "x"], false, "DT-21") { p in
      p.map(p.rep(0, inf, p.entry(p.tstr, p.int, cut: true)))
    },
    /// `?` does not absorb a cut failure.
    MatchCase("opt-entry-cut", ["a": "x"], false, "RFC 8610 §3.5.4") { p in
      p.map(p.seq([p.cut("a", p.int, 0, 1), p.wild]))
    },
    /// Nor does `? (…)`.
    MatchCase("opt-group-cut", ["a": "x"], false, "RFC 8610 Appendix C") { p in
      p.map(p.seq([p.rep(0, 1, p.cut("a", p.int)), p.wild]))
    },
    /// Nor does it through a sequence.
    MatchCase("opt-pair-cut", ["alg": "none", "key": h01], false, "RFC 8610 Appendix C") { p in
      p.map(p.seq([p.rep(0, 1, p.seq([p.cut("alg", p.int), p.cut("key", p.bstr)])), p.wild]))
    },
    /// `//` inside `*` absorbs it.
    MatchCase("cut-in-rep-alt", ["a": "x"], true, "DT-20") { p in
      p.map(p.rep(0, inf, p.choice([p.cut("a", p.int), p.entry(p.tstr, p.any)])))
    },
    /// Every alternative cut-fails.
    MatchCase("opt-alt-cut2", ["a": h01], false, "DT-20") { p in
      p.map(p.seq([p.rep(0, 1, p.choice([p.cut("a", p.int), p.cut("a", p.tstr)])), p.wild]))
    },
    /// Not every alternative cut-fails, "b" first.
    MatchCase("opt-alt-cut3", ["a": "x"], true, "DT-20") { p in
      p.map(p.seq([p.rep(0, 1, p.choice([p.cut("b", p.int), p.cut("a", p.int)])), p.wild]))
    },
    /// Not every alternative cut-fails, "a" first.
    MatchCase("opt-alt-cut4", ["a": "x"], true, "DT-20") { p in
      p.map(p.seq([p.rep(0, 1, p.choice([p.cut("a", p.int), p.cut("b", p.int)])), p.wild]))
    },
    /// A nested `//` absorbs it, then the outer one.
    MatchCase("alt-cut-last", ["a": "x"], true, "DT-20") { p in
      p.map(p.choice([p.choice([p.cut("b", p.int), p.cut("a", p.int)]), p.wild]))
    },
    /// A full cut entry, "a" first on the wire.
    MatchCase("full-cut-wild a,b", ["a": "x", "b": 1], false, "DT-18") { p in
      p.map(p.seq([p.entry(p.tstr, p.int, cut: true), p.wild]))
    },
    /// A full cut entry, "b" first on the wire.
    MatchCase("full-cut-wild b,a", ["b": 1, "a": "x"], false, "DT-18") { p in
      p.map(p.seq([p.entry(p.tstr, p.int, cut: true), p.wild]))
    },
    /// RFC 9052 §3.1's header map.
    MatchCase("rfc9052 kid", [4: "Alice Lovelace"], true, "RFC 8610 §3.5.4") { p in
      p.map(p.seq([p.entry(p.lit(4), p.bstr, 0, 1), p.entry(p.typeChoice([p.int, p.tstr]), p.any, 0, inf)]))
    },
    /// `* ("a": int)` cut-fails.
    MatchCase("rep-group-cut", ["a": "x"], false, "RFC 8610 Appendix C") { p in
      p.map(p.seq([p.rep(0, inf, p.cut("a", p.int)), p.wild]))
    },
    /// `//` absorbs the cut failure, and the wildcard takes what is left.
    MatchCase("seq-after-cut", ["a": 1, "b": "x"], true, "DT-20") { p in
      p.map(p.choice([p.seq([p.cut("a", p.int), p.cut("b", p.int)]), p.wild]))
    },
  ]
}
