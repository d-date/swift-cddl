import CBOR
import Foundation

@testable import CDDL

/// SplitMix64 (Steele, Lea and Flood, 2014): seeded, so a failing case reproduces from its seed (design §10.2).
struct SplitMix64: RandomNumberGenerator {
  private var state: UInt64

  init(seed: UInt64) {
    state = seed
  }

  mutating func next() -> UInt64 {
    state &+= 0x9E37_79B9_7F4A_7C15
    var z = state
    z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
    z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
    return z ^ (z >> 31)
  }

  /// A number in `0..<n`.
  mutating func below(_ n: Int) -> Int { Int.random(in: 0..<n, using: &self) }
  mutating func coin() -> Bool { next() & 1 == 0 }
}

/// The small programs and instances of design §10.2. A program has at most 12 nodes, counting groups and the
/// types that hold others, not the leaves (`#`, `int`, `tstr`, literals). It is built from entries with literal and
/// type keys, cuts, wildcards, sequences and group choices of 2 to 4, repetitions, named groups, type choices and
/// named types. A named type may refer back to an array or map that holds it, and every cycle goes through one, so
/// the reference always stops. An instance
/// has at most 6 items, not counting map keys: ints and texts in nested arrays and maps of up to 4. Both draw on the
/// same few values, so keys and values often meet.
struct Generator {
  static let maxNodes = 12
  static let maxItems = 6
  /// Every scalar of an instance, and every literal of a program.
  static let scalars: [CBORValue] = [0, 1, 2, "a", "b", "c"]

  var random: SplitMix64
  /// The nodes the program being made may still add.
  private var budget = 0
  /// Of ``budget``, what the node being made leaves for the siblings after it, one each.
  private var reserved = 0

  init(seed: UInt64) {
    random = SplitMix64(seed: seed)
  }

  /// A program and its root: a map type four times in five, an array type otherwise.
  mutating func program() -> (Program, TypeID) {
    var p = Program(rule: "generated")
    budget = Self.maxNodes
    reserved = 0
    let root = container(&p, array: random.below(5) == 0)
    return (p, root)
  }

  /// An instance whose top item is a map when `root` is a map type, and an array otherwise.
  mutating func instance(_ program: Program, _ root: TypeID) -> CBORValue {
    var items = Self.maxItems - 1
    if case .map = program.types[Int(root)] { return map(&items) }
    return array(&items)
  }

  /// `value` with the members of every map in it in a random wire order (design §6.4.3).
  mutating func permuted(_ value: CBORValue) -> CBORValue {
    value.reorderingMaps { $0.shuffle(using: &random) }
  }

  // MARK: Programs

  /// What the node about to be made may spend, itself included.
  private var spare: Int { budget - reserved }

  /// An array or map type, made before its group so that the group can name it.
  private mutating func container(_ p: inout Program, array: Bool) -> TypeID {
    budget -= 1
    let t = p.type(.never)
    let g = group(&p)
    p.types[Int(t)] = array ? .array(g) : .map(g)
    return t
  }

  private mutating func group(_ p: inout Program) -> GroupID {
    let spare = spare
    budget -= 1
    // Near the root, no lone entry: a map of one entry gives the same verdict with or without its cut.
    switch Int.random(in: spare < 2 ? 0..<4 : spare < 3 ? 0..<6 : spare < 6 ? 0..<11 : 4..<10, using: &random) {
    case 3 where !p.groups.isEmpty:
      // An earlier named group again. Every group made so far is complete, so this makes no cycle.
      return p.named(GroupID(random.below(p.groups.count)))
    case 0, 1, 3:
      let key = random.below(2) == 0 ? literal(&p) : leaf(&p)
      let value = type(&p)
      return p.group(.entry(key: key, cut: random.below(2) == 0, value: value, occurrence: occurrence()))
    case 2, 10:
      return p.entry(random.below(2) == 0 ? p.any : leaf(&p), p.any, 0, -1)  // a wildcard, such as `* tstr => any`
    case 4:
      let body = group(&p)
      return p.group(.repetition(occurrence(), body: body))
    case 5:
      let body = group(&p)
      return p.named(body)
    case 6, 7, 8:
      return p.seq(children(&p, spare))
    default:
      return p.choice(children(&p, spare))
    }
  }

  /// The 2 to 4 groups of a sequence or choice whose node had `spare` to spend.
  private mutating func children(_ p: inout Program, _ spare: Int) -> [GroupID] {
    let count = 2 + random.below(min(spare - 1, 4) - 1)
    reserved += count
    var groups: [GroupID] = []
    for _ in 0..<count {
      reserved -= 1
      groups.append(group(&p))
    }
    return groups
  }

  private mutating func type(_ p: inout Program) -> TypeID {
    switch random.below(spare < 1 ? 4 : spare < 2 ? 6 : 8) {
    case 0, 1: return leaf(&p)
    case 2, 3: return literal(&p)
    case 4:
      budget -= 1
      // Any earlier type: a complete one, or an array or map still being made, which makes a sound cycle.
      return p.type(.ref(TypeID(random.below(p.types.count))))
    case 5:
      budget -= 1
      let alternatives = [type(&p), type(&p)]
      return p.typeChoice(alternatives)
    case 6: return container(&p, array: true)
    default: return container(&p, array: false)
    }
  }

  /// `#`, `int` or `tstr`.
  private mutating func leaf(_ p: inout Program) -> TypeID {
    switch random.below(3) {
    case 0: p.any
    case 1: p.int
    default: p.tstr
    }
  }

  private mutating func literal(_ p: inout Program) -> TypeID {
    switch Self.scalars[random.below(Self.scalars.count)] {
    case .unsigned(let n): p.lit(Int64(n))
    case .text(let text): p.lit(text)
    default: preconditionFailure("Only ints and texts")
    }
  }

  /// `1`, `?`, `*`, `+`, `1*2`, `2*2` or `0*0`, normalised as lowering does (design §5.7).
  private mutating func occurrence() -> Occurrence {
    let bounds: [(UInt64, UInt64?)] = [(1, 1), (0, 1), (0, 1), (0, nil), (1, nil), (1, 2), (2, 2), (0, 0)]
    let (min, max) = bounds[random.below(bounds.count)]
    return Occurrence(min: min, max: max)
  }

  // MARK: Instances

  /// A value whose own item is paid for; a container spends `items` on what it holds.
  private mutating func value(_ items: inout Int) -> CBORValue {
    switch random.below(items > 0 ? 5 : 3) {
    case 0, 1, 2: Self.scalars[random.below(Self.scalars.count)]
    case 3: array(&items)
    default: map(&items)
    }
  }

  private mutating func array(_ items: inout Int) -> CBORValue {
    var elements: [CBORValue] = []
    for _ in 0..<random.below(min(items, 4) + 1) where items > 0 {
      items -= 1
      elements.append(value(&items))
    }
    return .array(elements)
  }

  /// Keys are scalars and cost no items, so that a map can hold more than two members. The larger of two draws, so
  /// that fewer maps are empty: a cut needs a member to examine.
  private mutating func map(_ items: inout Int) -> CBORValue {
    var keys = Self.scalars.shuffled(using: &random)
    var members: [(CBORValue, CBORValue)] = []
    let count = max(random.below(min(items, 4) + 1), random.below(min(items, 4) + 1))
    for _ in 0..<count where items > 0 {
      items -= 1
      members.append((keys.removeLast(), value(&items)))
    }
    return .map(try! CBORMap(members))
  }
}

extension CBORValue {
  /// The value with the members of every map in it, at any depth, put in the order `reorder` leaves them in.
  func reorderingMaps(_ reorder: (inout [(CBORValue, CBORValue)]) -> Void) -> CBORValue {
    switch self {
    case .array(let elements):
      return .array(elements.map { $0.reorderingMaps(reorder) })
    case .map(let map):
      var members = map.entries.map { ($0.key.reorderingMaps(reorder), $0.value.reorderingMaps(reorder)) }
      reorder(&members)
      return .map(try! CBORMap(members))
    case .tagged(let tag, let content):
      return .tagged(tag, content.reorderingMaps(reorder))
    default:
      return self
    }
  }
}

/// The substitutions of RFC 8610 Appendix C, which must not change a verdict (design §10.2, property 5), and
/// dropping cuts, which may.
extension Program {
  /// Every named group reference replaced by its parenthesised definition: the node takes its body's place.
  func inliningNamedGroups() -> Program {
    var p = self
    for index in p.groups.indices {
      while case .ref(let body) = p.groups[index] { p.groups[index] = p.groups[Int(body)] }
    }
    return p
  }

  /// Every repetition `n*m (G)` with n > 0 written as n copies of G, then `0*(m-n) (G)` unless m is n: `2*2 (E)`
  /// is `E, E` (design §6.4.2), and `+ (E)` is `E, * (E)`. For the small bounds of these tests.
  func unrollingRepetitions() -> Program {
    var p = self
    for index in p.groups.indices {
      guard case .repetition(let min, let max, let body) = p.groups[index], min > 0 else { continue }
      var copies = Array(repeating: body, count: Int(min))
      if max != min { copies.append(p.rep(0, max == -1 ? -1 : max - min, body)) }
      p.groups[index] = .sequence(p.addList(copies))
    }
    return p
  }

  /// Every cut dropped, to count the verdicts that depend on one (design §6.4.2).
  func droppingCuts() -> Program {
    var p = self
    for index in p.groups.indices {
      guard case .entry(let key, true, let value, let min, let max) = p.groups[index] else { continue }
      p.groups[index] = .entry(key: key, cut: false, value: value, min: min, max: max)
    }
    return p
  }

  /// Every entry `n*m K => V` written `n*m (K => V)`, `1*1` included.
  func parenthesisingEntries() -> Program {
    var p = self
    for index in p.groups.indices {
      guard case .entry(let key, let cut, let value, let min, let max) = p.groups[index] else { continue }
      let body = p.entry(key, value, cut: cut)
      p.groups[index] = .repetition(min: min, max: max, body: body)
    }
    return p
  }
}
