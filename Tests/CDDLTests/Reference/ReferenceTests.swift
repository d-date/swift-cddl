import CBOR
import Foundation
import Testing

@testable import CDDL

/// Design §6.3 and §10.2: the reference semantics of RFC 8610 §3.5 and Appendix C on the table of §6.3, the toy's
/// cases and the 0.1 types outside maps, and the properties that need only the reference.
@Suite struct ReferenceTests {
  static func verdict(_ row: MatchCase, program: Program? = nil, reversed: Bool = false) throws -> Bool {
    let instance = reversed ? row.instance.reorderingMaps { $0.reverse() } : row.instance
    return try ReferenceMatcher.verdict(program ?? row.program, row.root, instance)
  }

  @Test(arguments: MapCases.table)
  func designTableHolds(_ row: MatchCase) throws {
    #expect(try Self.verdict(row) == row.matches, "\(row.rule)")
    #expect(try Self.verdict(row, reversed: true) == row.matches, "in reversed wire order")
    #expect(try Self.verdict(row, program: row.program.inliningNamedGroups()) == row.matches, "named groups inlined")
    #expect(try Self.verdict(row, program: row.program.parenthesisingEntries()) == row.matches, "entries parenthesised")
    #expect(try Self.verdict(row, program: row.program.unrollingRepetitions()) == row.matches, "repetitions unrolled")
  }

  @Test(arguments: MapCases.toy)
  func toyCasesHold(_ row: MatchCase) throws {
    #expect(try Self.verdict(row) == row.matches, "\(row.rule)")
    #expect(try Self.verdict(row, reversed: true) == row.matches, "in reversed wire order")
  }

  // MARK: Types outside maps

  private static let h0102 = CBORValue.bytes(Data([0x01, 0x02]))

  static let types: [MatchCase] = [
    /// RFC 8610 Appendix C `#6.n(t)`: the number and the content.
    MatchCase("tag", .tagged(1, 5), true, "RFC 8610 Appendix C") { p in p.type(.tag(.value(1), content: p.int)) },
    /// The wrong number.
    MatchCase("tag-number", .tagged(2, 5), false, "RFC 8610 Appendix C") { p in p.type(.tag(.value(1), content: p.int)) },
    /// RFC 9682 §3.2 `#6.<t>`: the number as a uint matches t.
    MatchCase("tag-type", .tagged(1, "x"), true, "RFC 9682 §3.2") { p in
      p.type(.tag(.type(p.type(.integers(IntegerSet(Int65(0), Int65(1), exclusive: false)))), content: nil))
    },
    /// A number outside t.
    MatchCase("tag-type-out", .tagged(2, "x"), false, "RFC 9682 §3.2") { p in
      p.type(.tag(.type(p.type(.integers(IntegerSet(Int65(0), Int65(1), exclusive: false)))), content: nil))
    },
    /// Design §6.11.3 `#7.<24>`: simple values 32...255 have head number 24.
    MatchCase("simple-head-24", .simple(32), true, "design §6.11.3") { p in p.type(.simpleHead(p.lit(24))) },
    /// Simple value 16 has only its own.
    MatchCase("simple-head-16", .simple(16), false, "design §6.11.3") { p in p.type(.simpleHead(p.lit(24))) },
    /// `#7.<25>`: binary16 holds 1.5.
    MatchCase("float-head-25", .double(1.5), true, "design §6.11.3") { p in p.type(.simpleHead(p.lit(25))) },
    /// Binary16 does not hold 0.1.
    MatchCase("float-head-25-out", .double(0.1), false, "design §6.11.3") { p in p.type(.simpleHead(p.lit(25))) },
    /// `bstr .size 2`: the length as a synthetic uint.
    MatchCase("size-bstr", h0102, true, "RFC 8610 §3.8.1") { p in p.control(.size, p.bstr, p.lit(2)) },
    /// `tstr .size 1`.
    MatchCase("size-tstr", "ab", false, "RFC 8610 §3.8.1") { p in p.control(.size, p.tstr, p.lit(1)) },
    /// `uint .size 1` holds 255.
    MatchCase("size-uint", 255, true, "RFC 8610 §3.8.1, DT-30") { p in p.control(.size, p.type(.majors(1)), p.lit(1)) },
    /// But not 256.
    MatchCase("size-uint-out", 256, false, "RFC 8610 §3.8.1, DT-30") { p in p.control(.size, p.type(.majors(1)), p.lit(1)) },
    /// `uint .bits (0 / 2)`: 5 sets bits 0 and 2.
    MatchCase("bits-uint", 5, true, "RFC 8610 §3.8.2") { p in p.control(.bits, p.type(.majors(1)), p.typeChoice([p.lit(0), p.lit(2)])) },
    /// 6 sets bit 1.
    MatchCase("bits-uint-out", 6, false, "RFC 8610 §3.8.2") { p in p.control(.bits, p.type(.majors(1)), p.typeChoice([p.lit(0), p.lit(2)])) },
    /// `bstr .bits 9`: bit 9 is bit 1 of byte 1.
    MatchCase("bits-bstr", .bytes(Data([0x00, 0x02])), true, "RFC 8610 §3.8.2") { p in p.control(.bits, p.bstr, p.lit(9)) },
    /// `bstr .cbor int`.
    MatchCase("cbor", .bytes(Data([0x01])), true, "RFC 8610 §3.8.4") { p in p.control(.cbor, p.bstr, p.int) },
    /// Trailing bytes are not one item (DT-34).
    MatchCase("cbor-trailing", h0102, false, "RFC 8610 §3.8.4, DT-34") { p in p.control(.cbor, p.bstr, p.int) },
    /// `bstr .cborseq [* int]`.
    MatchCase("cborseq", h0102, true, "RFC 8610 §3.8.4") { p in p.control(.cborseq, p.bstr, p.array(p.entry(nil, p.int, 0, -1))) },
    /// An empty sequence is `[]` (DT-34).
    MatchCase("cborseq-empty", .bytes(Data()), true, "DT-34") { p in p.control(.cborseq, p.bstr, p.array(p.seq([]))) },
    /// `int .lt 1.5`, compared exactly.
    MatchCase("lt-float", 2, false, "RFC 8610 §3.8.6, DT-36") { p in p.control(.lt, p.int, p.type(.floats(FloatSet(1.5)))) },
    /// `int .ge -1`.
    MatchCase("ge", -1, true, "RFC 8610 §3.8.6") { p in p.control(.ge, p.int, p.lit(-1)) },
    /// `int .eq 1.0` takes 1: numbers by value.
    MatchCase("eq-value", 1, true, "DT-36") { p in p.control(.eq, p.int, p.type(.floats(FloatSet(1.0)))) },
    /// `tstr .ne "a"`.
    MatchCase("ne", "a", false, "RFC 8610 §3.8.6") { p in p.control(.ne, p.tstr, p.lit("a")) },
    /// `uint .default 1` validates as `.ne` (Q5).
    MatchCase("default", 1, false, "RFC 8610 §3.8.6, DT-37 (Q5)") { p in p.control(.default, p.type(.majors(1)), p.lit(1)) },
    /// `int .ne (0..5)`: a controller that is no constant is a set.
    MatchCase("ne-set", 3, false, "DT-36") { p in
      p.control(.ne, p.int, p.type(.integers(IntegerSet(Int65(0), Int65(5), exclusive: false))))
    },
    /// `int .and (0..5)`.
    MatchCase("and", 7, false, "RFC 8610 §3.8.5") { p in
      p.control(.and, p.int, p.type(.integers(IntegerSet(Int65(0), Int65(5), exclusive: false))))
    },
  ]

  @Test(arguments: types)
  func typesOutsideMapsHold(_ row: MatchCase) throws {
    #expect(try Self.verdict(row) == row.matches, "\(row.rule)")
  }

  // MARK: Properties (design §10.2)

  /// 10^5 generated cases per property, in chunks that run in parallel.
  static let chunks: [UInt64] = Array(0..<8)
  static let casesPerChunk: UInt64 = 12_500

  /// The verdicts of one chunk: the seeds where a variant disagreed, how many cases matched, and how many verdicts
  /// change when every cut is dropped, so that a generator making only failures, only matches, or cases that never
  /// reach a cut (design §6.4.2) cannot satisfy a property vacuously.
  struct Tally {
    var cases = 0
    var matches = 0
    var cutDependent = 0
    var disagreements: [UInt64] = []

    mutating func count(_ verdict: Bool, _ variants: [Bool], withoutCuts: Bool, seed: UInt64) {
      cases += 1
      if verdict { matches += 1 }
      if withoutCuts != verdict { cutDependent += 1 }
      if variants.contains(where: { $0 != verdict }) { disagreements.append(seed) }
    }

    func check() {
      #expect(disagreements.isEmpty, "seeds \(disagreements.prefix(10))")
      #expect(matches * 10 > cases, "\(matches) of \(cases) match")
      #expect((cases - matches) * 10 > cases, "\(matches) of \(cases) match")
      #expect(cutDependent * 100 > cases, "\(cutDependent) of \(cases) depend on a cut")
    }
  }

  /// Property 2: permuting the wire order of every map never changes the verdict (design §6.4.3). A random order
  /// may keep a map as it is; every map reversed changes each of two members or more. The reference always sorts,
  /// so here this checks only that; the machine, which keeps wire order where it may, is what it is for.
  @Test(arguments: chunks)
  func permutingWireOrderKeepsTheVerdict(chunk: UInt64) throws {
    var tally = Tally()
    for seed in chunk * Self.casesPerChunk..<(chunk + 1) * Self.casesPerChunk {
      var generator = Generator(seed: seed)
      let (program, root) = generator.program()
      let instance = generator.instance(program, root)
      let permuted = generator.permuted(instance)
      let reversed = instance.reorderingMaps { $0.reverse() }
      let verdict = try ReferenceMatcher.verdict(program, root, instance)
      let variants = [try ReferenceMatcher.verdict(program, root, permuted), try ReferenceMatcher.verdict(program, root, reversed)]
      let withoutCuts = try ReferenceMatcher.verdict(program.droppingCuts(), root, instance)
      tally.count(verdict, variants, withoutCuts: withoutCuts, seed: seed)
    }
    tally.check()
  }

  /// Property 5: RFC 8610 Appendix C's substitutions never change the verdict: a named group replaced by its
  /// parenthesised definition, `n*m K => V` written `n*m (K => V)` (reviews A-F1, A-F2), and `n*m (G)` unrolled
  /// into copies of G. The reference treats a named group as its body, so inlining is for the machine's memo.
  @Test(arguments: chunks)
  func appendixCSubstitutionsKeepTheVerdict(chunk: UInt64) throws {
    var tally = Tally()
    // Seeds apart from property 2's, so the two see different programs.
    for seed in chunk * Self.casesPerChunk..<(chunk + 1) * Self.casesPerChunk {
      var generator = Generator(seed: seed | 1 << 32)
      let (program, root) = generator.program()
      let instance = generator.instance(program, root)
      let verdict = try ReferenceMatcher.verdict(program, root, instance)
      let inlined = try ReferenceMatcher.verdict(program.inliningNamedGroups(), root, instance)
      let parenthesised = try ReferenceMatcher.verdict(program.parenthesisingEntries(), root, instance)
      let unrolled = try ReferenceMatcher.verdict(program.unrollingRepetitions(), root, instance)
      let withoutCuts = try ReferenceMatcher.verdict(program.droppingCuts(), root, instance)
      tally.count(verdict, [inlined, parenthesised, unrolled], withoutCuts: withoutCuts, seed: seed | 1 << 32)
    }
    tally.check()
  }

  /// Design §10.2: programs of at most 12 nodes using every construct it names, instances of at most 6 items.
  @Test func generatedCasesStayWithinTheirBounds() throws {
    var seen: Set<String> = []
    for seed in UInt64(0)..<1_000 {
      var generator = Generator(seed: seed)
      let (program, root) = generator.program()
      // Leaves do not count (Generator).
      let composites = program.types.count {
        switch $0 {
        case .choice, .array, .map, .ref: true
        default: false
        }
      }
      #expect(program.groups.count + composites <= Generator.maxNodes)
      for node in program.groups {
        switch node {
        case .entry(let key, let cut, _, _, _):
          if cut { seen.insert("cut") }
          if let key { seen.insert(program.literal(key) == nil ? "type key" : "literal key") }
        case .sequence(let list) where list.count > 2: seen.insert("sequence of 3 or more")
        case .choice: seen.insert("choice")
        case .repetition: seen.insert("repetition")
        case .ref: seen.insert("named group")
        default: break
        }
      }
      for (id, node) in program.types.enumerated() {
        guard case .ref(let target) = node else { continue }
        seen.insert(Self.reaches(program, from: target, TypeID(id)) ? "recursive type" : "named type")
      }
      var arena = Arena()
      var budget = Budget(CDDLValidationOptions())
      _ = try arena.append(generator.instance(program, root), parent: -1, budget: &budget)
      let keys = arena.kind.indices.reduce(0) { $0 + Int(arena.memberCount(ItemID($1)) ?? 0) }
      #expect(arena.kind.count - keys <= Generator.maxItems)
      if arena.kind.indices.contains(where: { arena.memberCount(ItemID($0)) ?? 0 > 2 }) { seen.insert("map of 3 or more") }
    }
    #expect(
      seen == [
        "cut", "type key", "literal key", "sequence of 3 or more", "choice", "repetition", "named group", "named type",
        "recursive type", "map of 3 or more",
      ]
    )
  }

  /// Whether type `target` can be reached from type `start`. Tests may recurse.
  private static func reaches(_ p: Program, from start: TypeID, _ target: TypeID) -> Bool {
    var types: Set<TypeID> = []
    var groups: Set<GroupID> = []
    func type(_ t: TypeID) -> Bool {
      guard t != target else { return true }
      guard types.insert(t).inserted else { return false }
      switch p.types[Int(t)] {
      case .choice(let list): return p.list(list).contains { type($0) }
      case .array(let g), .map(let g): return group(g)
      case .ref(let body): return type(body)
      default: return false
      }
    }
    func group(_ g: GroupID) -> Bool {
      guard groups.insert(g).inserted else { return false }
      switch p.groups[Int(g)] {
      case .entry(_, _, let value, _, _): return type(value)
      case .sequence(let list), .choice(let list): return p.list(list).contains { group($0) }
      case .repetition(_, _, let body), .ref(let body): return group(body)
      case .never: return false
      }
    }
    return type(start)
  }
}
