import CBOR
import Foundation
import Testing

@testable import CDDL

/// SplitMix64: seeded, so a failing case runs again from its seed (design §10.2).
struct SplitMix64 {
  var state: UInt64

  mutating func next() -> UInt64 {
    state &+= 0x9E37_79B9_7F4A_7C15
    var z = state
    z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
    z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
    return z ^ (z >> 31)
  }

  mutating func below(_ n: Int) -> Int { Int(next() % UInt64(n)) }
  mutating func coin() -> Bool { next() & 1 == 0 }
}

/// Small random programs and values (design §10.2). Programs are DAGs, so the reference terminates: choices,
/// sequences, repetitions, named types and groups, literal and type keys, cuts, tags and the 0.1 controls. Values
/// hold integers, text, arrays, maps, tags and byte strings that carry an encoded value.
struct ProgramGenerator {
  var random: SplitMix64
  var build = IRBuilder()
  /// Every map picks in key order, rather than each map at random.
  let keyOrder: Bool
  /// Keys that look alike (1, 1.0, 1.5, -0.0, NaN, h'61', true, null, [1]) and maps of up to 16 members, so that
  /// literal keys are found both by a scan and through an index (design §6.4.4).
  let wide: Bool
  private var refs: [TypeID] = []
  private var groupRefs: [GroupID] = []

  static let occurrences: [(Int32, Int32)] = [(1, 1), (0, 1), (0, -1), (1, -1), (2, 2), (1, 2), (0, 2), (2, -1)]

  init(seed: UInt64, keyOrder: Bool, wide: Bool = false) {
    random = SplitMix64(state: seed)
    self.keyOrder = keyOrder
    self.wide = wide
  }

  mutating func leaf() -> TypeID {
    switch random.below(16) {
    case 0: return build.any()
    case 1: return build.int()
    case 2: return build.uint()
    case 3: return build.tstr()
    case 4: return build.integer(Int64(random.below(3)))
    case 5: return build.text(["a", "b", "c"][random.below(3)])
    case 6: return build.choice(build.integer(Int64(random.below(3))), build.text(["a", "b"][random.below(2)]))
    case 7: return build.range(0, Int64(random.below(3)))
    case 8: return build.control(.size, build.tstr(), build.integer(1))
    case 9: return build.control(.size, build.uint(), build.integer(0))
    case 10: return build.control(.bits, build.uint(), build.range(0, 1))
    case 11: return build.control(.lt, build.int(), build.integer(1))
    case 12: return build.control(.eq, build.any(), build.text("a"))
    case 13: return build.tag(.value(1), build.int())
    case 14: return build.tag(.type(build.range(1, 2)), nil)
    default: return build.choice(build.tstr(), build.int())
    }
  }

  mutating func keyType() -> TypeID {
    if wide, random.coin() {
      switch random.below(7) {
      case 0: return build.number(1)
      case 1: return build.bytes([0x61])
      case 2: return build.type(.simple(SimpleSet(21...21)))
      case 3: return build.integer(-1)
      case 4: return build.number(0)
      case 5: return build.float()
      default: return build.number(1.5)
      }
    }
    switch random.below(8) {
    case 0: return build.tstr()
    case 1: return build.int()
    case 2: return build.any()
    case 3: return build.integer(Int64(random.below(3)))
    case 4: return build.text(["a", "b", "c"][random.below(3)])
    case 5: return build.ref(build.text(["a", "b", "c"][random.below(3)]))
    case 6: return build.choice(build.text("a"), build.text("b"))
    default: return build.range(0, 1)
    }
  }

  mutating func type(_ depth: Int) -> TypeID {
    if depth <= 0 { return leaf() }
    switch random.below(11) {
    case 0, 1: return leaf()
    case 2: return build.choice(type(depth - 1), type(depth - 1))
    case 3, 4: return build.array(group(depth - 1, inMap: false))
    case 5, 6: return build.map(group(depth - 1, inMap: true), keyOrder: keyOrder || random.coin())
    case 7:
      if !refs.isEmpty, random.coin() { return refs[random.below(refs.count)] }
      let ref = build.ref(type(depth - 1))
      refs.append(ref)
      return ref
    case 8: return build.control(.ne, type(depth - 1), type(depth - 1))
    case 9: return build.control(.cbor, build.bstr(), type(depth - 1))
    default: return build.control(.and, type(depth - 1), type(depth - 1))
    }
  }

  mutating func group(_ depth: Int, inMap: Bool) -> GroupID {
    if depth <= 0 || random.below(3) == 0 { return entry(depth, inMap: inMap) }
    switch random.below(6) {
    case 0:
      let children = (0..<random.below(4)).map { _ in group(depth - 1, inMap: inMap) }
      return build.group(.sequence(build.program.addList(children)))
    case 1:
      // No alternatives at all, as an undefined `$$x` has, now and then (design §6.2).
      let alternatives = (0..<random.below(4)).map { _ in group(depth - 1, inMap: inMap) }
      return build.group(.choice(build.program.addList(alternatives)))
    case 2:
      let (min, max) = Self.occurrences[random.below(Self.occurrences.count)]
      return build.repetition(min, max, group(depth - 1, inMap: inMap))
    case 3:
      if !groupRefs.isEmpty, random.coin() { return groupRefs[random.below(groupRefs.count)] }
      let ref = build.ref(group: group(depth - 1, inMap: inMap))
      groupRefs.append(ref)
      return ref
    default: return entry(depth, inMap: inMap)
    }
  }

  mutating func entry(_ depth: Int, inMap: Bool) -> GroupID {
    let (min, max) = Self.occurrences[random.below(Self.occurrences.count)]
    let value = random.below(3) == 0 ? type(depth - 1) : leaf()
    guard inMap, random.below(12) != 0 else { return build.entry(min, max, value) }
    return build.entry(min, max, keyType(), cut: random.coin(), value)
  }

  mutating func value(_ depth: Int) -> CBORValue {
    switch depth <= 0 ? random.below(5) : random.below(10) {
    case 0: return CBORValue(random.below(3))
    case 1: return .text(["a", "b", "c", "dd"][random.below(4)])
    case 2: return -1
    case 3: return .text(["a", "b"][random.below(2)])
    case 4: return CBORValue(random.below(2))
    case 5, 6: return .array((0..<random.below(5)).map { _ in value(depth - 1) })
    case 7: return .tagged(UInt64(random.below(3)), value(depth - 1))
    case 8: return .bytes(value(depth - 1).encoded)
    default: return map(depth)
    }
  }

  /// A map of distinct keys, with values `depth - 1` deep.
  mutating func map(_ depth: Int) -> CBORValue {
    let keys: [CBORValue] =
      wide
      ? [0, 1, 2, "a", "b", "c", "dd", -1, .double(1), .double(1.5), .bytes(Data([0x61])), true, .null, [1], .float(-0.0), .double(.nan)]
      : [0, 1, 2, "a", "b", "c", "dd"]
    var used = Set<Int>()
    var members: [(CBORValue, CBORValue)] = []
    for _ in 0..<random.below(wide ? 17 : 7) {
      let key = random.below(keys.count)
      if used.insert(key).inserted { members.append((keys[key], value(depth - 1))) }
    }
    return cborMap(members)
  }
}

/// Design §10.2: properties of the machine on generated programs and values, against the reference matcher of §6.3.
@Suite struct ReferencePropertyTests {
  /// Steps enough for every generated case.
  static let ample = CDDLValidationOptions(maxSteps: 10_000_000)

  static func machine(_ program: Program, _ value: CBORValue, _ root: TypeID, options: CDDLValidationOptions = ample)
    throws(CDDLValidationError) -> Bool
  {
    var machine = Machine(program: program, options: options)
    return try machine.matches(value, root)
  }

  /// The result of the map group `group` against `value`, and the verdict of `root`, its map type.
  static func mapOutcome(_ program: Program, _ value: CBORValue, _ group: GroupID, _ root: TypeID) throws -> [Int32] {
    var machine = Machine(program: program, options: ample)
    return [try machine.mapResult(value, group), try Self.machine(program, value, root) ? 1 : 0]
  }

  static func hex(_ value: CBORValue) -> String { value.encoded.map { String(format: "%02x", $0) }.joined() }

  /// Property 1: the machine's verdict is the reference's, in wire order or key order, with keys that look alike.
  @Test(arguments: [(false, false), (true, false), (false, true), (true, true)])
  func theMachineAgreesWithTheReference(keyOrder: Bool, wide: Bool) throws {
    for seed in 0..<UInt64(2_500) {
      var generator = ProgramGenerator(seed: seed &* 7_919, keyOrder: keyOrder, wide: wide)
      let root = generator.type(4)
      for _ in 0..<4 {
        let value = generator.value(3)
        var reference = ReferenceMatcher(generator.build.program)
        let expected = reference.matches(root, reference.item(value))
        let verdict = try Self.machine(generator.build.program, value, root)
        #expect(verdict == expected, "seed \(seed), value \(Self.hex(value))")
      }
    }
  }

  /// Property 1 for map groups: the three results ok, fail and cutFail of §6.3's `mapMatch`, members left or not.
  @Test func mapGroupResultsAgreeWithTheReference() throws {
    for seed in 0..<UInt64(5_000) {
      var generator = ProgramGenerator(seed: seed &* 104_729, keyOrder: seed % 2 == 0, wide: seed % 3 == 0)
      let group = generator.group(4, inMap: true)
      generator.build.program.keyOrderNeeded[Int(group)] = seed % 2 == 0
      let program = generator.build.program
      for _ in 0..<4 {
        let value = generator.map(3)
        var reference = ReferenceMatcher(program)
        var state = reference.mapState(reference.item(value), group)
        let expected = reference.mapMatch(group, &state).rawValue
        var machine = Machine(program: program, options: Self.ample)
        #expect(try machine.mapResult(value, group) == expected, "seed \(seed), value \(Self.hex(value))")
      }
    }
  }

  /// `value` with the members of every map in it shuffled.
  static func shuffled(_ value: CBORValue, _ random: inout SplitMix64) -> CBORValue {
    switch value {
    case .array(let elements): return .array(elements.map { shuffled($0, &random) })
    case .tagged(let number, let content): return .tagged(number, shuffled(content, &random))
    case .map(let map):
      var members = map.entries.map { ($0.key, shuffled($0.value, &random)) }
      for i in members.indices.dropFirst().reversed() { members.swapAt(i, random.below(i + 1)) }
      return cborMap(members)
    default: return value
    }
  }

  /// Property 2, design §6.4.3: no wire order changes a verdict, or the result of a map group, where maps pick in
  /// key order, or where no entry with a type key is bounded and maps pick in wire order.
  @Test(arguments: [true, false])
  func wireOrderChangesNoVerdict(keyOrder: Bool) throws {
    for seed in 0..<UInt64(2_500) {
      var generator = ProgramGenerator(seed: seed &* 31_337, keyOrder: keyOrder, wide: seed % 3 == 0)
      let group = generator.group(4, inMap: true)
      let root = generator.build.map(group, keyOrder: keyOrder)
      var program = generator.build.program
      if !keyOrder {
        for id in program.groups.indices {
          program.keyOrderNeeded[id] = false
          if case .entry(let key?, let cut, let value, let min, _) = program.groups[id], program.literal(key) == nil {
            program.groups[id] = .entry(key: key, cut: cut, value: value, min: min, max: -1)
          }
        }
      }
      for _ in 0..<4 {
        let value = generator.map(3)
        let expected = try Self.mapOutcome(program, value, group, root)
        for _ in 0..<2 {
          let other = Self.shuffled(value, &generator.random)
          #expect(try Self.mapOutcome(program, other, group, root) == expected, "seed \(seed), \(Self.hex(value)) and \(Self.hex(other))")
        }
      }
    }
  }

  /// Property 3, design §6.13: the steps a validation took are enough for it, and fewer give the same verdict or
  /// `.limitExceeded(.steps)`.
  @Test func fewerStepsChangeNoVerdict() throws {
    for seed in 0..<UInt64(3_000) {
      var generator = ProgramGenerator(seed: seed &* 48_271, keyOrder: seed % 2 == 0)
      let root = generator.type(4)
      let program = generator.build.program
      let value = generator.value(3)
      var full = Machine(program: program, options: Self.ample)
      let verdict = try full.matches(value, root)
      let steps = Int(Self.ample.stepLimit - full.budget.steps)
      #expect(try Self.machine(program, value, root, options: CDDLValidationOptions(maxSteps: steps)) == verdict, "seed \(seed)")
      for limit in [steps - 1, steps / 2, steps / 3 + 1, 8] {
        do throws(CDDLValidationError) {
          let limited = try Self.machine(program, value, root, options: CDDLValidationOptions(maxSteps: limit))
          #expect(limited == verdict, "seed \(seed), limit \(limit)")
        } catch .limitExceeded(.steps) {
        }
      }
    }
  }

  /// App. C: `program` with every named group's reference replaced by its definition, and every `n*m K => V` by
  /// `n*m (K => V)`.
  static func substituted(_ program: Program) -> Program {
    var program = program
    for id in program.groups.indices {
      switch program.groups[id] {
      case .ref(let body):
        program.groups[id] = program.groups[Int(body)]
      case .entry(let key, let cut, let value, let min, let max):
        let one = program.addGroup(.entry(key: key, cut: cut, value: value, min: 1, max: 1), program.groupOrigins[id])
        program.groups[id] = .repetition(min: min, max: max, body: one)
      default:
        break
      }
    }
    return program
  }

  /// Property 5, RFC 8610 Appendix C: a name may be replaced by its "(parenthesized if needed) definition", so
  /// substituting named groups and parenthesising entries changes no verdict, nor the result of a map group (design
  /// §6.4.2, findings A-F1, A-F2).
  @Test func substitutingDefinitionsChangesNoVerdict() throws {
    for seed in 0..<UInt64(2_500) {
      var generator = ProgramGenerator(seed: seed &* 65_537, keyOrder: seed % 2 == 0, wide: seed % 3 == 0)
      let root = generator.type(4)
      let group = generator.group(4, inMap: true)
      let map = generator.build.map(group, keyOrder: seed % 2 == 0)
      let program = generator.build.program
      let substituted = Self.substituted(program)
      for _ in 0..<4 {
        let value = generator.value(3)
        #expect(try Self.machine(substituted, value, root) == Self.machine(program, value, root), "seed \(seed), \(Self.hex(value))")
        let members = generator.map(3)
        let expected = try Self.mapOutcome(program, members, group, map)
        #expect(try Self.mapOutcome(substituted, members, group, map) == expected, "seed \(seed), \(Self.hex(members))")
      }
    }
  }
}
