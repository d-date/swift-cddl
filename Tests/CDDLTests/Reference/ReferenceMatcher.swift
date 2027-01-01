import CBOR

@testable import CDDL

/// Design §6.3: the semantics of this library, written as the recursive matcher that defines them. Test-only, and
/// the one place where recursion over the input is allowed; the machine of §6.5 must agree with it (§10.2).
///
/// No limit applies, so it is for small inputs only.
struct ReferenceMatcher {
  let ir: Program
  var arena = Arena()
  var budget = Budget(CDDLValidationOptions(maxSteps: .max, maxDecodedBytes: .max))

  /// What a map group gives: the machine's results 0, 1 and 2.
  enum MapResult: Int32 {
    case fail = 0
    case ok = 1
    case cutFail = 2
  }

  /// One match of a map: the members not consumed yet, and the picks to undo.
  struct MapState {
    let map: ItemID
    /// Wire positions, in the order entries examine them (design §6.4.3).
    let order: [Int32]
    var consumed: [Bool]
    var trail: [Int32] = []

    var mark: Int { trail.count }
    var unconsumedCount: Int { consumed.count { !$0 } }

    mutating func consume(_ position: Int32) {
      consumed[Int(position)] = true
      trail.append(position)
    }

    mutating func undo(to mark: Int) {
      while trail.count > mark { consumed[Int(trail.removeLast())] = false }
    }
  }

  init(_ ir: Program) {
    self.ir = ir
  }

  /// Flattens `value` to match it.
  mutating func item(_ value: CBORValue) -> ItemID {
    try! arena.append(value, parent: -1, budget: &budget)
  }

  /// A match of the map `map` against `group`, in key order when the group needs it (design §6.4.3).
  mutating func mapState(_ map: ItemID, _ group: GroupID) -> MapState {
    let count = arena.memberCount(map)!
    var order = Array(0..<count)
    if ir.keyOrderNeeded[Int(group)] {
      let encodings = order.map { Array(try! arena.value[Int(arena.member(map, $0).key)].deterministicEncoding()) }
      order.sort { encodings[Int($0)].lexicographicallyPrecedes(encodings[Int($1)]) }
    }
    return MapState(map: map, order: order, consumed: Array(repeating: false, count: Int(count)))
  }

  /// RFC 8610 Appendix C, `type` through `type2`.
  mutating func matches(_ t: TypeID, _ x: ItemID) -> Bool {
    switch ir.types[Int(t)] {
    case .any: return true
    case .choice(let list):
      for a in ir.list(list) where matches(a, x) { return true }  // PEG order (App. A)
      return false
    case .ref(let body): return matches(body, x)
    case .array(let g):
      guard let count = arena.arrayCount(x) else { return false }
      return arrayEnd(g, x, 0) == count  // every element consumed
    case .map(let g):
      guard arena.memberCount(x) != nil else { return false }
      var m = mapState(x, g)
      return mapMatch(g, &m) == .ok && m.unconsumedCount == 0  // nothing left unpicked (§3.5.3)
    case .tag(let numbers, let content):
      guard let tag = arena.tag(x) else { return false }
      switch numbers {
      case .any: break
      case .value(let n): guard n == tag.number else { return false }
      case .type(let n): guard matches(n, synthetic(tag.number, x)) else { return false }  // RFC 9682 §3.2
      }
      return content.map { matches($0, tag.content) } ?? true
    case .simpleHead(let n):
      // Design §6.11.3: the head numbers n for which `#7.n` holds x.
      var heads: [UInt64] = []
      switch arena.kind[Int(x)] {
      case .simple(let value) where value < 24: heads = [UInt64(value)]
      case .simple(let value) where value >= 32: heads = [UInt64(value), 24]
      case .float(let bits): heads = [(FloatWidth.half, 25), (.single, 26), (.double, 27)].filter { $0.0.represents(bits) }.map { $0.1 }
      default: break
      }
      for head in heads where matches(n, synthetic(head, x)) { return true }
      return false
    case .control(let c): return control(ir.controls[Int(c)], x)  // §6.9
    case let node: return try! arena.scalarMatches(node, x, in: ir, budget: &budget)  // §6.11
    }
  }

  /// PEG over array elements: the end position, or nil (App. A). Keys are ignored (App. C).
  mutating func arrayEnd(_ g: GroupID, _ a: ItemID, _ start: Int32) -> Int32? {
    switch ir.groups[Int(g)] {
    case .entry(_, _, let value, let min, let max):
      var (n, p): (Int32, Int32) = (0, start)
      while max == -1 || n < max, p < arena.arrayCount(a)!, matches(value, arena.element(a, p)) {
        n += 1
        p += 1
      }
      return n >= min ? p : nil  // greedy, never gives back
    case .sequence(let list):
      var p = start
      for h in ir.list(list) {
        guard let q = arrayEnd(h, a, p) else { return nil }
        p = q
      }
      return p
    case .choice(let list):
      for h in ir.list(list) { if let q = arrayEnd(h, a, start) { return q } }  // first success locks in
      return nil
    case .repetition(let min, let max, let body):
      var (n, p): (Int32, Int32) = (0, start)
      while max == -1 || n < max, let q = arrayEnd(body, a, p) {
        if q == p { return p }  // zero width: repeats for free
        n += 1
        p = q
      }
      return n >= min ? p : nil
    case .ref(let body): return arrayEnd(body, a, start)
    case .never: return nil
    }
  }

  /// §3.5.3 picking and §3.5.4 cuts. On anything but `.ok` the caller undoes this group's picks.
  mutating func mapMatch(_ g: GroupID, _ m: inout MapState) -> MapResult {
    switch ir.groups[Int(g)] {
    case .entry(let key, let cut, let value, let min, let max):
      guard let key else { return min == 0 ? .ok : .fail }  // keyless: no member (App. C)
      var n: Int32 = 0
      for p in m.order where !m.consumed[Int(p)] {  // §6.4.3 order
        guard max == -1 || n < max else { break }  // a full entry examines nothing more (§6.4.2)
        let (k, v) = arena.member(m.map, p)
        guard matches(key, k) else { continue }
        if matches(value, v) {
          m.consume(p)
          n += 1
        } else if cut {
          return .cutFail  // §3.5.4: locked in by the key
        }  // non-cut: the member stays
      }
      return n >= min ? .ok : .fail
    case .sequence(let list):
      for h in ir.list(list) {
        let r = mapMatch(h, &m)
        if r != .ok { return r }  // a cut failure passes through
      }
      return .ok
    case .choice(let list):
      let mark = m.mark
      var allCut = true
      for h in ir.list(list) {
        let r = mapMatch(h, &m)
        if r == .ok { return .ok }  // the first success locks in (App. A)
        m.undo(to: mark)  // a failed alternative leaves no trace
        allCut = allCut && r == .cutFail
      }
      // Only `//` absorbs a cut failure. No alternatives cut nothing (§6.2, `$$x`), where §6.3's text says cutFail.
      return allCut && !list.isEmpty ? .cutFail : .fail
    case .repetition(let min, let max, let body):
      var n: Int32 = 0
      while max == -1 || n < max {
        let mark = m.mark
        switch mapMatch(body, &m) {
        case .cutFail: return .cutFail  // occurrences do not absorb it (§3.5.4)
        case .fail:
          m.undo(to: mark)  // a failed iteration consumes nothing
          return n >= min ? .ok : .fail
        case .ok:
          if m.mark == mark { return .ok }  // zero width: repeats for free
          n += 1
        }
      }
      return .ok
    case .ref(let body): return mapMatch(body, &m)
    case .never: return .fail
    }
  }

  /// RFC 8610 §3.8 as design §6.9 has it in 0.1: the target, then the operator.
  mutating func control(_ c: Control, _ x: ItemID) -> Bool {
    guard matches(c.target, x) else { return false }
    switch c.op {
    case .and, .within:
      return matches(c.controller, x)
    case .size:
      switch (arena.kind[Int(x)], arena.value[Int(x)]) {
      case (_, .bytes(let bytes)): return matches(c.controller, synthetic(UInt64(bytes.count), x))
      case (_, .text(let text)): return matches(c.controller, synthetic(UInt64(text.utf8.count), x))
      case (.uint(let v), _):
        // v < 256^N for an N of the constant controller; N ≥ 8 holds every uint.
        guard case .integers(let sizes) = ir.resolved(c.controller) else { return false }
        if sizes.ranges.contains(where: { $0.upperBound >= Int65(8) }) { return true }
        return (0..<8).contains { sizes.contains(Int65(Int64($0))) && v < 1 << (8 * $0) }
      default: return false
      }
    case .bits:
      var bits: [UInt64] = []
      switch (arena.kind[Int(x)], arena.value[Int(x)]) {
      case (_, .bytes(let bytes)):
        for (i, byte) in bytes.enumerated() { bits += (0..<8).filter { byte & 1 << $0 != 0 }.map { UInt64(8 * i + $0) } }
      case (.uint(let v), _): bits = (0..<64).filter { v >> $0 & 1 != 0 }
      default: return false
      }
      for bit in bits where !matches(c.controller, synthetic(bit, x)) { return false }
      return true
    case .cbor, .cborseq:
      guard case .bytes(let bytes) = arena.value[Int(x)],
        case .success(let payload) = try! budget.decode(bytes, asSequence: c.op == .cborseq)
      else { return false }
      return matches(c.controller, try! arena.append(payload, parent: x, budget: &budget))
    case .lt, .le, .gt, .ge:
      guard let constant = ir.literal(c.controller), let order = compare(x, constant) else { return false }
      switch c.op {
      case .lt: return order < 0
      case .le: return order <= 0
      case .gt: return order > 0
      default: return order >= 0
      }
    case .eq, .ne, .default:
      let equality = c.op == .eq
      guard let constant = ir.literal(c.controller) else { return matches(c.controller, x) == equality }  // membership
      switch constant {
      case .integer, .float: return (compare(x, constant) == 0) == equality  // numbers by value
      default: return (try! arena.scalarKey(x, budget: &budget) == constant) == equality
      }
    }
  }

  /// How the number `x` compares with `constant`, exactly; nil when either is no number, or NaN (design §6.9).
  func compare(_ x: ItemID, _ constant: ScalarKey) -> Int? {
    enum Number {
      case integer(Int65)
      case float(Double)
    }
    let a: Number
    switch arena.kind[Int(x)] {
    case .uint(let n): a = .integer(Int65(negative: false, argument: n))
    case .nint(let n): a = .integer(Int65(negative: true, argument: n))
    case .float(let bits): a = .float(Double(bitPattern: bits))
    default: return nil
    }
    switch (a, constant) {
    case (.integer(let p), .integer(let q)): return p < q ? -1 : q < p ? 1 : 0
    case (.integer(let p), .float(let q)): return p.compare(Double(bitPattern: q))
    case (.float(let p), .integer(let q)): return q.compare(p).map { -$0 }
    case (.float(let p), .float(let bits)):
      let q = Double(bitPattern: bits)
      return p.isNaN || q.isNaN ? nil : p < q ? -1 : p > q ? 1 : 0
    default: return nil
    }
  }

  /// The interned synthetic uint `value` derived from `x` (design §6.1).
  mutating func synthetic(_ value: UInt64, _ x: ItemID) -> ItemID {
    try! arena.intern(.unsigned(value), from: x, budget: &budget)
  }
}
