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
}

/// The small programs and instances of design §10.2. A program has at most 12 nodes, built from entries with
/// literal and type keys, cuts, sequences, group choices, repetitions, named groups and type choices, and has no
/// cycle, so the reference always stops. An instance has at most 6 items: ints and texts in nested arrays and maps.
/// Both draw on the same few values, so keys and values often meet.
struct Generator {
  static let maxNodes = 12
  static let maxItems = 6
  /// Every scalar of an instance, and every literal of a program.
  static let scalars: [CBORValue] = [0, 1, 2, "a", "b", "c"]

  var random: SplitMix64

  init(seed: UInt64) {
    random = SplitMix64(seed: seed)
  }

  /// A program and its root: a map type four times in five, an array type otherwise.
  mutating func program() -> (Program, TypeID) {
    while true {
      var p = Program(rule: "generated")
      let root = random.below(5) == 0 ? p.array(group(&p, 0)) : p.map(group(&p, 0))
      // ponytail: rejection keeps the bound exact; the generator's depth limit keeps rejections rare.
      if p.types.count + p.groups.count <= Self.maxNodes { return (p, root) }
    }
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

  private mutating func group(_ p: inout Program, _ depth: Int) -> GroupID {
    switch random.below(depth < 2 ? 7 : 2) {
    case 0, 1:
      let key = random.below(2) == 0 ? literal(&p) : leaf(&p)
      let value = type(&p, depth + 1)
      return p.group(.entry(key: key, cut: random.below(2) == 0, value: value, occurrence: occurrence()))
    case 2:
      let groups = [group(&p, depth + 1), group(&p, depth + 1)]
      return p.seq(groups)
    case 3:
      let groups = [group(&p, depth + 1), group(&p, depth + 1)]
      return p.choice(groups)
    case 4:
      let body = group(&p, depth + 1)
      return p.group(.repetition(occurrence(), body: body))
    case 5 where !p.groups.isEmpty:
      // An earlier named group again. Every group made so far is complete, so this makes no cycle.
      return p.named(GroupID(random.below(p.groups.count)))
    default:
      let body = group(&p, depth + 1)
      return p.named(body)
    }
  }

  private mutating func type(_ p: inout Program, _ depth: Int) -> TypeID {
    switch random.below(depth < 2 ? 7 : 4) {
    case 0, 1: return leaf(&p)
    case 2, 3: return literal(&p)
    case 4:
      let alternatives = [type(&p, depth + 1), type(&p, depth + 1)]
      return p.typeChoice(alternatives)
    case 5: return p.array(group(&p, depth + 1))
    default: return p.map(group(&p, depth + 1))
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
    let bounds: [(UInt64, UInt64?)] = [(1, 1), (1, 1), (0, 1), (0, nil), (1, nil), (1, 2), (2, 2), (0, 0)]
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
    for _ in 0..<random.below(min(items, 3) + 1) where items > 0 {
      items -= 1
      elements.append(value(&items))
    }
    return .array(elements)
  }

  private mutating func map(_ items: inout Int) -> CBORValue {
    var keys = Self.scalars.shuffled(using: &random)
    var members: [(CBORValue, CBORValue)] = []
    for _ in 0..<random.below(min(items / 2, 3) + 1) where items >= 2 {
      items -= 2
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

/// The substitutions of RFC 8610 Appendix C, which must not change a verdict (design §10.2, property 5).
extension Program {
  /// Every named group reference replaced by its parenthesised definition: the node takes its body's place.
  func inliningNamedGroups() -> Program {
    var p = self
    for index in p.groups.indices {
      while case .ref(let body) = p.groups[index] { p.groups[index] = p.groups[Int(body)] }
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
