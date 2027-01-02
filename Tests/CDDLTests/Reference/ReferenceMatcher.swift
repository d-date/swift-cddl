import CBOR
import Foundation

@testable import CDDL

/// The reference semantics of design §6.3: the library's definition of a verdict, written as directly as RFC 8610
/// §3.5 and Appendix C read, as the oracle for small inputs (§10.2). It recurses, so it lives in tests only.
///
/// Members are always picked in RFC 8949 §4.2.1 key order, whatever ``Program/keyOrderNeeded`` says. The flag only
/// lets the machine keep wire order where the order cannot change the verdict (§6.4.3); comparing the machine, with
/// the flag as the static checks (§5.8) set it, with this matcher is what checks that claim. With
/// `followingKeyOrderFlag`, as design §6.3 writes it, a map group picks in key order only where the flag is set, so
/// that a machine run on a program whose flags are set by hand has an oracle too.
///
/// Steps are unlimited by default: the reference answers with a verdict or the error a payload raises
/// (`.limitExceeded(.depth)` or `.limitExceeded(.decodedBytes)`), never `.limitExceeded(.steps)` in practice.
struct ReferenceMatcher {
  /// What a group makes of a map (design §6.2): a cut failure passes through sequences and occurrences, and only
  /// `//` absorbs it.
  /// The raw values are those of ``Machine/mapResult(_:_:)``.
  enum MapResult: Int32, Sendable {
    case fail = 0
    case ok = 1
    case cutFail = 2
  }

  let ir: Program
  var arena = Arena()
  var budget: Budget
  /// Whether a map group picks in wire order where ``Program/keyOrderNeeded`` is not set.
  let followingKeyOrderFlag: Bool
  /// `.cbor` and `.cborseq` payloads by the item they come from, each decoded once (design §6.1); `nil` where the
  /// bytes are not one valid data item.
  private var payloads: [Payload: ItemID?] = [:]

  private struct Payload: Hashable {
    let item: ItemID
    let sequence: Bool
  }

  init(
    _ ir: Program,
    options: CDDLValidationOptions = CDDLValidationOptions(maxSteps: .max),
    followingKeyOrderFlag: Bool = false
  ) {
    self.ir = ir
    budget = Budget(options)
    self.followingKeyOrderFlag = followingKeyOrderFlag
  }

  /// Whether `value` matches type `root` of `program`.
  static func verdict(
    _ program: Program,
    _ root: TypeID,
    _ value: CBORValue,
    options: CDDLValidationOptions = CDDLValidationOptions(maxSteps: .max)
  ) throws(CDDLValidationError) -> Bool {
    var matcher = ReferenceMatcher(program, options: options)
    return try matcher.matches(root, matcher.item(value))
  }

  /// Flattens `value` to match it.
  mutating func item(_ value: CBORValue) throws(CDDLValidationError) -> ItemID {
    try arena.append(value, parent: -1, budget: &budget)
  }

  /// A match of the map `map` against the map group `group`.
  func mapState(_ map: ItemID, _ group: GroupID) -> MapState {
    MapState(arena, map: map, keyOrder: !followingKeyOrderFlag || ir.keyOrderNeeded[Int(group)])
  }

  /// RFC 8610 Appendix C, `type` through `type2`.
  mutating func matches(_ t: TypeID, _ x: ItemID) throws(CDDLValidationError) -> Bool {
    let node = ir.types[Int(t)]
    switch node {
    case .choice(let list):
      // PEG order (App. A); a type matches one item, so the order changes no verdict.
      for alternative in ir.list(list) {
        if try matches(alternative, x) { return true }
      }
      return false
    case .ref(let body):
      return try matches(body, x)
    case .array(let g):
      guard let count = arena.arrayCount(x) else { return false }
      return try arrayEnd(g, x, 0) == count  // every element consumed
    case .map(let g):
      guard arena.memberCount(x) != nil else { return false }
      var m = mapState(x, g)
      return try mapMatch(g, &m) == .ok && m.unconsumedCount == 0  // nothing left unpicked (§3.5.3)
    case .tag(let numbers, let content):
      guard let (number, inner) = arena.tag(x), try tagNumber(numbers, number, x) else { return false }
      guard let content else { return true }
      return try matches(content, inner)
    case .simpleHead(let t):
      // RFC 9682 §3.2: one of the item's head numbers (design §6.11.3).
      for n in headNumbers(x) {
        if try matches(t, intern(n, x)) { return true }
      }
      return false
    case .control(let index):
      return try control(ir.controls[Int(index)], x)
    default:
      return try arena.scalarMatches(node, x, in: ir, budget: &budget)  // §6.11
    }
  }

  /// PEG over array elements: the end position, or nil (App. A). Keys are ignored (App. C).
  mutating func arrayEnd(_ g: GroupID, _ a: ItemID, _ start: Int32) throws(CDDLValidationError) -> Int32? {
    let count = arena.arrayCount(a)!
    switch ir.groups[Int(g)] {
    case .entry(_, _, let value, let min, let max):
      var n: Int32 = 0
      var p = start
      while max == -1 || n < max, p < count, try matches(value, arena.element(a, p)) {
        n += 1
        p += 1
      }
      return n >= min ? p : nil  // greedy, never gives back
    case .sequence(let list):
      var p = start
      for h in ir.list(list) {
        guard let q = try arrayEnd(h, a, p) else { return nil }
        p = q
      }
      return p
    case .choice(let list):
      for h in ir.list(list) {
        if let q = try arrayEnd(h, a, start) { return q }  // the first success locks in
      }
      return nil
    case .repetition(let min, let max, let body):
      var n: Int32 = 0
      var p = start
      while max == -1 || n < max, let q = try arrayEnd(body, a, p) {
        if q == p { return p }  // zero width: repeats for free
        n += 1
        p = q
      }
      return n >= min ? p : nil
    case .ref(let body):
      return try arrayEnd(body, a, start)
    case .never:
      return nil
    }
  }

  /// RFC 8610 §3.5.3 picking and §3.5.4 cuts (design §6.4.2). On anything but `.ok` the caller undoes this
  /// group's picks.
  mutating func mapMatch(_ g: GroupID, _ m: inout MapState) throws(CDDLValidationError) -> MapResult {
    switch ir.groups[Int(g)] {
    case .entry(let key, let cut, let value, let min, let max):
      guard let key else { return min == 0 ? .ok : .fail }  // keyless: no member (App. C)
      var n: Int32 = 0
      for p in m.members.indices where !m.consumed[p] {  // §6.4.3 order
        if max != -1 && n == max { break }  // a full entry picks nothing more, so it examines nothing more
        guard try matches(key, m.members[p].key) else { continue }
        if try matches(value, m.members[p].value) {
          m.consume(p)
          n += 1
        } else if cut {
          return .cutFail  // §3.5.4: locked in by the key
        }  // without a cut the member stays for later entries (§3.5.4 "does match")
      }
      return n >= min ? .ok : .fail
    case .sequence(let list):
      for h in ir.list(list) {
        let r = try mapMatch(h, &m)
        if r != .ok { return r }  // a cut failure passes through
      }
      return .ok
    case .choice(let list):
      let mark = m.mark
      // An empty choice, an undefined `$$x`, fails plainly (RFC 8610 §3.9), not vacuously by cut.
      var allCut = !list.isEmpty
      for h in ir.list(list) {
        let r = try mapMatch(h, &m)
        if r == .ok { return .ok }  // the first success locks in (App. A)
        m.undo(to: mark)  // a failed alternative leaves no trace
        allCut = allCut && r == .cutFail
      }
      return allCut ? .cutFail : .fail  // only `//` absorbs a cut failure
    case .repetition(let min, let max, let body):
      var n: Int32 = 0
      while max == -1 || n < max {
        let mark = m.mark
        switch try mapMatch(body, &m) {
        case .cutFail:
          return .cutFail  // occurrences do not absorb it (§3.5.4)
        case .fail:
          m.undo(to: mark)  // a failed iteration consumes nothing
          return n >= min ? .ok : .fail
        case .ok:
          if m.mark == mark { return .ok }  // zero width: repeats for free
          n += 1
        }
      }
      return .ok
    case .ref(let body):
      return try mapMatch(body, &m)
    case .never:
      return .fail
    }
  }

  // MARK: Tags, head numbers and controls

  private mutating func tagNumber(_ numbers: TagNumbers, _ number: UInt64, _ x: ItemID) throws(CDDLValidationError) -> Bool {
    switch numbers {
    case .any: true
    case .value(let n): n == number
    case .type(let t): try matches(t, intern(number, x))  // `#6.<t>` (RFC 9682 §3.2)
    }
  }

  /// The n for which `#7.n` matches `x` (design §6.11.3): a simple value's number, and 24 as well for 32...255;
  /// 25, 26 and 27 for a float as far as each width holds its value.
  private func headNumbers(_ x: ItemID) -> [UInt64] {
    switch arena.kind[Int(x)] {
    case .simple(let s): s >= 32 ? [UInt64(s), 24] : [UInt64(s)]
    case .float(let bits): [(FloatWidth.half, 25), (.single, 26), (.double, 27)].filter { $0.0.represents(bits) }.map(\.1)
    default: []
    }
  }

  /// The 0.1 controls of RFC 8610 §3.8 as design §6.9 reads them. Lowering has already rejected the controllers
  /// these cases trap on.
  private mutating func control(_ c: Control, _ x: ItemID) throws(CDDLValidationError) -> Bool {
    guard try matches(c.target, x) else { return false }
    let kind = arena.kind[Int(x)]
    let value = arena.value[Int(x)]
    switch c.op {
    case .and, .within:
      return try matches(c.controller, x)
    case .size:
      switch (kind, value) {
      case (.bytes, .bytes(let bytes)): return try matches(c.controller, intern(UInt64(bytes.count), x))
      case (.text, .text(let text)): return try matches(c.controller, intern(UInt64(text.utf8.count), x))
      case (.uint(let v), _):
        guard case .integers(let sizes) = ir.resolved(c.controller) else { preconditionFailure("A uint .size needs a constant") }
        // v < 256^N for some N in the set: some N at least the number of bytes v takes (DT-30).
        let needed = Int65(Int64((v.bitWidth - v.leadingZeroBitCount + 7) / 8))
        return sizes.ranges.contains { needed <= $0.upperBound }
      default: return false
      }
    case .bits:
      var numbers: [UInt64] = []
      switch (kind, value) {
      case (.bytes, .bytes(let bytes)):
        for (index, byte) in bytes.enumerated() {
          for bit in 0..<8 where byte & 1 << bit != 0 { numbers.append(UInt64(index * 8 + bit)) }
        }
      case (.uint(let v), _):
        numbers = (0..<64).filter { v & 1 << $0 != 0 }.map { UInt64($0) }
      default: return false  // DT-31
      }
      for n in numbers {
        guard try matches(c.controller, intern(n, x)) else { return false }
      }
      return true
    case .cbor, .cborseq:
      guard case .bytes(let bytes) = value, let payload = try payload(bytes, of: x, sequence: c.op == .cborseq) else { return false }
      return try matches(c.controller, payload)
    case .lt, .le, .gt, .ge:
      guard let bound = ir.literal(c.controller) else { preconditionFailure("An order control needs a numeric constant") }
      guard let order = compare(x, bound) else { return false }  // not a number, or NaN
      switch c.op {
      case .lt: return order < 0
      case .le: return order <= 0
      case .gt: return order > 0
      default: return order >= 0
      }
    case .eq:
      guard let constant = ir.literal(c.controller) else { return try matches(c.controller, x) }  // as `.and`
      return try equal(x, constant)
    case .ne, .default:
      // Q5: `.default` validates as `.ne`.
      guard let constant = ir.literal(c.controller) else { return try !matches(c.controller, x) }
      return try !equal(x, constant)
    }
  }

  /// The item `bytes` decode to, as `.cbor`, or wrapped in `0x9f … 0xff` as `.cborseq` (RFC 8610 §3.8.4); `nil`
  /// when they are not exactly one valid item. Decoded once per item and kind, under the budget's depth and bytes.
  private mutating func payload(_ bytes: Data, of x: ItemID, sequence: Bool) throws(CDDLValidationError) -> ItemID? {
    let key = Payload(item: x, sequence: sequence)
    if let known = payloads[key] { return known }
    var encoded = bytes
    if sequence { encoded = Data([0x9F]) + bytes + Data([0xFF]) }
    var item: ItemID?
    if case .success(let decoded) = try budget.decode(encoded) {
      item = try arena.append(decoded, parent: x, budget: &budget)
    }
    payloads[key] = item
    return item
  }

  /// The synthetic uint `n` that a control derived from `x` (design §6.1).
  private mutating func intern(_ n: UInt64, _ x: ItemID) throws(CDDLValidationError) -> ItemID {
    try arena.intern(.unsigned(n), from: x, budget: &budget)
  }

  /// RFC 8610 §3.8.6 on a scalar constant (DT-36): numbers by value, so `int .eq 1.0` takes 1; anything else by
  /// RFC 8949 §5.6.1.
  private mutating func equal(_ x: ItemID, _ constant: ScalarKey) throws(CDDLValidationError) -> Bool {
    if let order = compare(x, constant) { return order == 0 }
    return try arena.scalarKey(x, budget: &budget) == constant
  }

  /// How the number `x` compares with the number `bound`, exactly (design §6.9): negative, zero or positive; `nil`
  /// unless both are numbers, or when either is NaN.
  private func compare(_ x: ItemID, _ bound: ScalarKey) -> Int? {
    let integer: Int65
    switch arena.kind[Int(x)] {
    case .uint(let n): integer = Int65(negative: false, argument: n)
    case .nint(let n): integer = Int65(negative: true, argument: n)
    case .float(let bits):
      let float = Double(bitPattern: bits)
      switch bound {
      case .integer(let other): return other.compare(float).map { -$0 }
      case .float(let other):
        let other = Double(bitPattern: other)
        if float.isNaN || other.isNaN { return nil }
        return float < other ? -1 : float == other ? 0 : 1
      default: return nil
      }
    default: return nil
    }
    switch bound {
    case .integer(let other): return integer < other ? -1 : integer == other ? 0 : 1
    case .float(let other): return integer.compare(Double(bitPattern: other))
    default: return nil
    }
  }

  /// A map being matched (design §6.3): its members in RFC 8949 §4.2.1 key order, or in wire order without
  /// `keyOrder`, which of them are consumed, and the trail of picks, whose length is a mark to undo to.
  struct MapState {
    let members: [(key: ItemID, value: ItemID)]
    private(set) var consumed: [Bool]
    private(set) var trail: [Int] = []

    init(_ arena: Arena, map: ItemID, keyOrder: Bool = true) {
      let wire = (0..<arena.memberCount(map)!).map { arena.member(map, $0) }
      if keyOrder {
        // Keys are unique (RFC 8949 §5.6), so the order is total.
        // ponytail: a key holding a `.raw` item that is not deterministic traps here; encode through the arena if a
        // test ever needs one.
        let keys = wire.map { try! Array(arena.value[Int($0.key)].deterministicEncoding()) }
        members = wire.indices.sorted { keys[$0].lexicographicallyPrecedes(keys[$1]) }.map { wire[$0] }
      } else {
        members = wire
      }
      consumed = Array(repeating: false, count: members.count)
    }

    var mark: Int { trail.count }
    var unconsumedCount: Int { members.count - trail.count }

    mutating func consume(_ position: Int) {
      consumed[position] = true
      trail.append(position)
    }

    mutating func undo(to mark: Int) {
      while trail.count > mark { consumed[trail.removeLast()] = false }
    }
  }
}
