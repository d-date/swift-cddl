import CBOR

#if canImport(FoundationEssentials)
  import FoundationEssentials
#else
  import Foundation
#endif

/// The matching machine of design §6.5: the reference semantics of §6.3, with every call a ``Frame`` on an explicit
/// stack and every return the one result register, so the value and the schema decide only how tall the stack
/// grows, and steps bound that. Each resumption of a frame costs a step (§6.13).
///
/// One machine validates one value. Types are memoised at `.ref` nodes per item, and array groups at `.ref` nodes per
/// array and position (§6.6); map groups are not (Q11).
struct Machine {
  let program: Program
  private(set) var arena = Arena()
  var budget: Budget
  /// Per item: how deep below the top-level value it is, or -1 for an interned synthetic item, on which no failure
  /// is kept: its control keeps one on its target instead (design §6.1, §6.8).
  private var depth: [Int32] = []
  private var frames: [Frame] = []
  /// The maps being matched, innermost last.
  private var maps: [MapState] = []
  private var generation: Int32 = 0
  private var indexes: [MapIndex] = []
  private var indexOf: [ItemID: Int32] = [:]
  private var typeMemo: [MemoKey: Bool] = [:]
  private var arrayMemo: [MemoKey: Int32] = [:]
  /// Memo entries stop being stored here, and are computed again and paid for instead (design §6.6).
  private let memoLimit: Int
  /// The item each byte string decodes to, under `.cbor` (node 0) or `.cborseq` (node 1); -1 when it does not.
  private var payloads: [MemoKey: ItemID] = [:]
  private var literalKeys: [TypeID: LiteralKey?] = [:]
  private(set) var failure: Failure?

  /// One call of the reference semantics (design §6.3) that has not returned yet: a type against an item, or a group
  /// against the elements of an array from a position, or against the members of a map.
  struct Frame {
    enum Context: UInt8 {
      case type
      case array
      case map
    }

    var context: Context
    var node: Int32
    /// The item of a type, the array item of an array group, the index into ``Machine/maps`` of a map group.
    var item: Int32
    /// Where an array group starts; a trail mark or a member in a map group.
    var mark: Int32
    /// Resume point: 0 on the first step.
    var pc: Int32 = 0
    /// A position in the array, or a candidate list.
    var i: Int32 = 0
    /// Occurrences so far.
    var n: Int32 = 0
    /// A map group choice: every alternative so far ended in a cut failure.
    var allCut = true
    /// The innermost node outside the prelude, for ``CDDLMismatch/rule`` and ``CDDLMismatch/span`` (design §6.8).
    var site: Origin
  }

  /// What a step of a frame asks for: run `child` and resume with its result, or return `result`.
  ///
  /// Results: a type 1 or 0; an array group the position it ends at, or -1; a map group 1 (ok), 0 (fail) or 2 (cut
  /// failure, design §6.2).
  enum Step {
    case call(Frame)
    case done(Int32)
  }

  /// The failure kept for the mismatch: the one deepest in the value, the first of equals (design §6.8).
  struct Failure {
    var depth: Int32
    var item: ItemID
    var site: Origin
    var reason: String
  }

  /// A key type that is a single scalar (design §6.4.4): its value set and its key.
  struct LiteralKey {
    let node: TypeNode
    let key: ScalarKey
  }

  init(program: Program, options: CDDLValidationOptions) {
    self.program = program
    budget = Budget(options)
    memoLimit = Int(options.stepLimit) / 4
  }

  /// Flattens `value`, a step per item, and matches it against the type `node`.
  mutating func matches(_ value: CBORValue, _ node: TypeID) throws(CDDLValidationError) -> Bool {
    let root = try arena.append(value, parent: -1, budget: &budget)
    addDepths()
    let site = program.typeOrigins[Int(node)]
    return try run(Frame(context: .type, node: node, item: root, mark: 0, site: site)) == 1
  }

  /// Flattens `value`, a map, and matches its members against the group `group`: 1 ok, 0 fail, 2 cut failure, with
  /// members left unconsumed or not (design §6.3's `mapMatch`, for comparing the two).
  mutating func mapResult(_ value: CBORValue, _ group: GroupID) throws(CDDLValidationError) -> Int32 {
    let root = try arena.append(value, parent: -1, budget: &budget)
    addDepths()
    precondition(arena.memberCount(root) != nil, "mapResult takes a map")
    try openMap(root, group)
    let site = program.groupOrigins[Int(group)]
    let result = try run(Frame(context: .map, node: group, item: Int32(maps.count - 1), mark: 0, site: site))
    maps.removeLast()
    return result
  }

  /// The failure that reached deepest into the value (design §6.8), once ``matches(_:_:)`` has returned `false`.
  /// `rule` is the rule validated, named when no node outside the prelude failed.
  func mismatch(rule: String) -> CDDLMismatch {
    let failure = failure ?? Failure(depth: 0, item: 0, site: Origin(span: -1, rule: -1), reason: "does not match")
    let path = arena.path(to: failure.item)
    guard failure.site.span >= 0 else {
      let span = CDDLSpan(source: "prelude", utf8Offsets: 0..<0, line: 1, column: 1)
      return CDDLMismatch(path: path, rule: rule, span: span, reason: failure.reason)
    }
    let span = program.spanTable[Int(failure.site.span)]
    return CDDLMismatch(path: path, rule: program.ruleNames[Int(failure.site.rule)], span: span, reason: failure.reason)
  }

  // MARK: The loop

  private mutating func run(_ root: Frame) throws(CDDLValidationError) -> Int32 {
    frames = [root]
    var result: Int32 = 0
    while let top = frames.indices.last {
      try budget.charge(1)
      var frame = frames[top]
      let step: Step
      switch frame.context {
      case .type: step = try stepType(&frame, result)
      case .array: step = try stepArray(&frame, result)
      case .map: step = try stepMap(&frame, result)
      }
      switch step {
      case .call(let child):
        frames[top] = frame
        frames.append(child)
      case .done(let value):
        frames.removeLast()
        result = value
      }
    }
    return result
  }

  /// A call of `node` in `context` from `parent`.
  func call(_ context: Frame.Context, _ node: Int32, _ item: Int32, mark: Int32 = 0, from parent: Frame) -> Step {
    let origin = context == .type ? program.typeOrigins[Int(node)] : program.groupOrigins[Int(node)]
    return .call(Frame(context: context, node: node, item: item, mark: mark, site: origin.span >= 0 ? origin : parent.site))
  }

  /// Keeps `reason` as the mismatch when `item` is deeper than the failure kept so far, and returns `result`.
  mutating func fail(_ item: ItemID, _ frame: Frame, _ reason: String, result: Int32 = 0) -> Step {
    let depth = depth[Int(item)]
    if depth >= 0, depth > (failure?.depth ?? -1) {
      failure = Failure(depth: depth, item: item, site: frame.site, reason: reason)
    }
    return .done(result)
  }

  // MARK: Items

  /// Records the depth of the items flattened since the last call.
  mutating func addDepths() {
    for id in depth.count..<arena.kind.count {
      let up = Int(arena.parent[id])
      depth.append(up < 0 ? 0 : depth[up] < 0 ? -1 : depth[up] + 1)
    }
  }

  /// The interned synthetic uint `value` that a control derived from `item` (design §6.1).
  mutating func synthetic(_ value: UInt64, from item: ItemID) throws(CDDLValidationError) -> ItemID {
    let id = try arena.intern(.unsigned(value), from: item, budget: &budget)
    while depth.count < arena.kind.count { depth.append(-1) }
    return id
  }

  /// The item that the byte string `item` decodes to under `.cbor`, or `.cborseq` when `asSequence`, decoded and
  /// flattened once (design §6.1); `nil` when the bytes are not that.
  mutating func payload(of item: ItemID, asSequence: Bool) throws(CDDLValidationError) -> ItemID? {
    let key = MemoKey(node: asSequence ? 1 : 0, item: item)
    if let known = payloads[key] { return known >= 0 ? known : nil }
    guard case .bytes(let bytes) = arena.value[Int(item)] else { return nil }
    var id: ItemID = -1
    if case .success(let value) = try budget.decode(bytes, asSequence: asSequence) {
      id = try arena.append(value, parent: item, budget: &budget)
      addDepths()
    }
    payloads[key] = id
    return id >= 0 ? id : nil
  }

  private var memoIsFull: Bool { typeMemo.count + arrayMemo.count >= memoLimit }

  /// ``Program/resolved(_:)``, a step for each `.ref` followed (design §6.13): a chain of aliases is as long as the
  /// schema makes it. The static checks have rejected cycles of `.ref`s, and the steps would end one.
  mutating func resolved(_ id: TypeID) throws(CDDLValidationError) -> TypeNode {
    var node = program.types[Int(id)]
    while case .ref(let next) = node {
      try budget.charge(1)
      node = program.types[Int(next)]
    }
    return node
  }

  // MARK: Types

  private mutating func stepType(_ f: inout Frame, _ result: Int32) throws(CDDLValidationError) -> Step {
    let item = f.item
    let node = program.types[Int(f.node)]
    switch node {
    case .any:
      return .done(1)
    case .never, .majors, .head, .integers, .floats, .text, .bytes, .simple:
      if try arena.scalarMatches(node, item, in: program, budget: &budget) { return .done(1) }
      return fail(item, f, "is not in this type")
    case .simpleHead(let type):
      if f.pc > 0, result == 1 { return .done(1) }
      let heads = headNumbers(item)
      guard f.pc < heads.count else { return fail(item, f, "has no head number in this type") }
      f.pc += 1
      return call(.type, type, try synthetic(heads[Int(f.pc) - 1], from: item), from: f)
    case .tag(let numbers, let content):
      guard let tag = arena.tag(item) else { return fail(item, f, "is not a tag") }
      switch f.pc {
      case 0:
        switch numbers {
        case .any: break
        case .value(let number): guard number == tag.number else { return fail(item, f, "has another tag number") }
        case .type(let type):
          f.pc = 1
          return call(.type, type, try synthetic(tag.number, from: item), from: f)
        }
      case 1:
        guard result == 1 else { return fail(item, f, "has a tag number not in this type") }
      default:
        return .done(result)
      }
      guard let content else { return .done(1) }
      f.pc = 2
      return call(.type, content, tag.content, from: f)
    case .choice(let list):
      if f.pc > 0, result == 1 { return .done(1) }
      guard f.pc < list.count else { return fail(item, f, "matches none of the alternatives") }
      f.pc += 1
      return call(.type, program.lists[Int(list.lowerBound + f.pc - 1)], item, from: f)
    case .array(let group):
      guard let count = arena.arrayCount(item) else { return fail(item, f, "is not an array") }
      if f.pc == 0 {
        f.pc = 1
        return call(.array, group, item, mark: 0, from: f)
      }
      if result == count { return .done(1) }
      if result >= 0 { return fail(arena.element(item, result), f, "is an element that no entry takes") }
      return fail(item, f, "has elements that do not match the group")
    case .map(let group):
      if f.pc == 0 {
        guard arena.memberCount(item) != nil else { return fail(item, f, "is not a map") }
        try openMap(item, group)
        f.pc = 1
        return call(.map, group, Int32(maps.count - 1), from: f)
      }
      let state = maps.removeLast()
      guard result == 1 else { return fail(item, f, "has members that do not match the group") }
      guard state.taken == state.count else { return fail(leftover(state), f, "is a key that no entry takes") }
      return .done(1)
    case .ref(let body):
      let key = MemoKey(node: f.node, item: item)
      if f.pc == 0 {
        if let known = typeMemo[key] { return .done(known ? 1 : 0) }
        f.pc = 1
        return call(.type, body, item, from: f)
      }
      if !memoIsFull { typeMemo[key] = result == 1 }
      return .done(result)
    case .control(let index):
      return try stepControl(&f, program.controls[Int(index)], result)
    }
  }

  /// The numbers n for which `#7.n` holds `item` (design §6.11.3), in the order `#7.<t>` tries them: a simple
  /// value's number, and 24 as well above 31; 25, 26 and 27 for the widths that hold a float's value.
  private func headNumbers(_ item: ItemID) -> [UInt64] {
    switch arena.kind[Int(item)] {
    case .simple(let value) where value < 24: [UInt64(value)]
    case .simple(let value) where value >= 32: [UInt64(value), 24]
    case .float(let bits):
      (FloatWidth.half.represents(bits) ? [25] : []) + (FloatWidth.single.represents(bits) ? [26] : []) + [27]
    default: []
    }
  }

  // MARK: Arrays (RFC 8610 Appendix A: a PEG over the elements)

  private mutating func stepArray(_ f: inout Frame, _ result: Int32) throws(CDDLValidationError) -> Step {
    let array = f.item
    switch program.groups[Int(f.node)] {
    case .entry(_, _, let value, let min, let max):
      // Keys are annotations only (RFC 8610 Appendix C). Greedy, and never gives back (Appendix A).
      if f.pc == 0 {
        f.pc = 1
        f.i = f.mark
      } else if result == 1 {
        f.n += 1
        f.i += 1
      } else {
        return f.n >= min ? .done(f.i) : fail(arena.element(array, f.i), f, "is an element that does not match the entry", result: -1)
      }
      if max == -1 || f.n < max, f.i < arena.arrayCount(array)! {
        return call(.type, value, arena.element(array, f.i), from: f)
      }
      return f.n >= min ? .done(f.i) : fail(array, f, "has too few elements for the entry", result: -1)
    case .sequence(let list):
      if f.pc == 0 {
        f.i = f.mark
      } else if result < 0 {
        return .done(-1)
      } else {
        f.i = result
      }
      guard f.pc < list.count else { return .done(f.i) }
      f.pc += 1
      return call(.array, program.lists[Int(list.lowerBound + f.pc - 1)], array, mark: f.i, from: f)
    case .choice(let list):
      // The first alternative that succeeds locks in (Appendix A).
      if f.pc > 0, result >= 0 { return .done(result) }
      guard f.pc < list.count else { return .done(-1) }
      f.pc += 1
      return call(.array, program.lists[Int(list.lowerBound + f.pc - 1)], array, mark: f.mark, from: f)
    case .repetition(let min, let max, let body):
      if f.pc == 0 {
        f.pc = 1
        f.i = f.mark
      } else if result < 0 {
        return .done(f.n >= min ? f.i : -1)
      } else if result == f.i {
        // An iteration that takes nothing would do the same again, so the rest are satisfied.
        return .done(f.i)
      } else {
        f.n += 1
        f.i = result
        if max != -1, f.n == max { return .done(f.i) }
      }
      return call(.array, body, array, mark: f.i, from: f)
    case .ref(let body):
      let key = MemoKey(node: f.node, item: array, position: f.mark)
      if f.pc == 0 {
        if let known = arrayMemo[key] { return .done(known) }
        f.pc = 1
        return call(.array, body, array, mark: f.mark, from: f)
      }
      if !memoIsFull { arrayMemo[key] = result }
      return .done(result)
    case .never:
      return .done(-1)
    }
  }

  // MARK: Maps (RFC 8610 §3.5.3 picking, §3.5.4 cuts)

  private mutating func stepMap(_ f: inout Frame, _ result: Int32) throws(CDDLValidationError) -> Step {
    let slot = Int(f.item)
    switch program.groups[Int(f.node)] {
    case .entry(let key, let cut, let value, let min, let max):
      return try stepEntry(&f, result, key: key, cut: cut, value: value, min: min, max: max)
    case .sequence(let list):
      // A cut failure passes through (design §6.4.2).
      if f.pc > 0, result != 1 { return .done(result) }
      guard f.pc < list.count else { return .done(1) }
      f.pc += 1
      return call(.map, program.lists[Int(list.lowerBound + f.pc - 1)], f.item, from: f)
    case .choice(let list):
      if f.pc == 0 {
        f.mark = Int32(maps[slot].trail.count)
      } else if result == 1 {
        return .done(1)
      } else {
        // A failed alternative leaves no trace; only `//` absorbs a cut failure (design §6.4.2).
        try undo(slot, to: f.mark)
        f.allCut = f.allCut && result == 2
      }
      // A choice of no alternatives cut nothing, so it fails plainly (design §6.2, `$$x`).
      guard f.pc < list.count else { return .done(f.allCut && !list.isEmpty ? 2 : 0) }
      f.pc += 1
      return call(.map, program.lists[Int(list.lowerBound + f.pc - 1)], f.item, from: f)
    case .repetition(let min, let max, let body):
      if f.pc > 0 {
        switch result {
        // Occurrences do not absorb a cut failure (RFC 8610 §3.5.4).
        case 2: return .done(2)
        case 1:
          // An iteration that takes nothing would do the same again, so the rest are satisfied.
          if maps[slot].trail.count == f.mark { return .done(1) }
          f.n += 1
          if max != -1, f.n == max { return .done(1) }
        default:
          // A failed iteration takes nothing.
          try undo(slot, to: f.mark)
          return .done(f.n >= min ? 1 : 0)
        }
      }
      f.pc = 1
      f.mark = Int32(maps[slot].trail.count)
      return call(.map, body, f.item, from: f)
    case .ref(let body):
      if f.pc == 0 {
        f.pc = 1
        return call(.map, body, f.item, from: f)
      }
      return .done(result)
    case .never:
      return fail(maps[slot].map, f, "needs a member of an undefined group socket")
    }
  }

  /// `min*max key => value`, with `^` when `cut` (design §6.2).
  ///
  /// A literal key finds its one member through the map's index. A type key takes from its candidate list, which it
  /// extends from the frontier when no candidate is free: pc 1 has checked the key of member `mark`, pc 2 its value
  /// (without a cut, a candidate is a member whose key and value match); pc 3 has checked the value of the free
  /// candidate `mark` before a cut entry takes it. `i` is the list, `n` the members taken.
  private mutating func stepEntry(
    _ f: inout Frame,
    _ result: Int32,
    key: TypeID?,
    cut: Bool,
    value: TypeID,
    min: Int32,
    max: Int32
  ) throws(CDDLValidationError) -> Step {
    let slot = Int(f.item)
    let map = maps[slot].map
    // A keyless entry takes no member (RFC 8610 Appendix C, `grpent`).
    guard let key else { return min == 0 ? .done(1) : fail(map, f, "needs a member for an entry without a key") }

    if let literal = try literalKey(key) {
      if f.pc == 0 {
        guard let member = try member(withKey: literal, slot), !consumed(member, slot) else {
          return min == 0 ? .done(1) : fail(map, f, "has no member with this key")
        }
        f.pc = 1
        f.mark = member
        return call(.type, value, arena.member(map, member).value, from: f)
      }
      if result == 1 {
        try take(f.mark, slot)
        return min <= 1 ? .done(1) : fail(map, f, "has too few members for the entry")
      }
      // RFC 8610 §3.5.4: a cut locks the member in by its key, so the map fails; without one it stays.
      if cut { return fail(arena.member(map, f.mark).value, f, "is the value of a cut key and does not match", result: 2) }
      return min == 0 ? .done(1) : fail(map, f, "has no member with this key whose value matches")
    }

    switch f.pc {
    case 0:
      f.i = candidateList(f.node, slot)
    case 1:
      if result == 1, !cut {
        f.pc = 2
        return call(.type, value, arena.member(map, f.mark).value, from: f)
      }
      classify(f.mark, f.i, slot, candidate: result == 1)
    case 2:
      classify(f.mark, f.i, slot, candidate: result == 1)
    default:
      guard result == 1 else {
        return fail(arena.member(map, f.mark).value, f, "is the value of a cut key and does not match", result: 2)
      }
      try take(f.mark, slot)
      f.n += 1
    }
    // A full entry examines nothing more (design §6.4.2).
    while max == -1 || f.n < max {
      if let place = maps[slot].lists[Int(f.i)].firstFree() {
        let member = maps[slot].lists[Int(f.i)].members[Int(place)]
        if cut {
          f.pc = 3
          f.mark = member
          return call(.type, value, arena.member(map, member).value, from: f)
        }
        try take(member, slot)
        f.n += 1
        continue
      }
      let rank = maps[slot].lists[Int(f.i)].frontier
      guard rank < maps[slot].count else { break }
      f.pc = 1
      f.mark = maps[slot].member(at: rank)
      return call(.type, key, arena.member(map, f.mark).key, from: f)
    }
    return f.n >= min ? .done(1) : fail(map, f, "has too few members for the entry")
  }

  /// `key` as a literal key (design §6.4.4) when it is a single scalar, looked up once per validation.
  private mutating func literalKey(_ key: TypeID) throws(CDDLValidationError) -> LiteralKey? {
    if let known = literalKeys[key] { return known }
    let node = try resolved(key)
    let literal = program.literal(of: node).map { LiteralKey(node: node, key: $0) }
    literalKeys[key] = .some(literal)
    return literal
  }

  /// The wire position of the member whose key is `literal`: a scan in a map of up to 8 members, else the map's
  /// index, built on first need at a step per member, and a lookup at a step per 64 bytes of the literal (design
  /// §6.4.4).
  private mutating func member(withKey literal: LiteralKey, _ slot: Int) throws(CDDLValidationError) -> Int32? {
    let map = maps[slot].map
    let count = maps[slot].count
    if count <= 8 {
      for position in 0..<count where try arena.scalarMatches(literal.node, arena.member(map, position).key, in: program, budget: &budget) {
        return position
      }
      return nil
    }
    let index = Int(maps[slot].index)
    if indexes[index].literals == nil {
      var literals: [ScalarKey: Int32] = [:]
      for position in 0..<count {
        try budget.charge(1)
        if let key = try arena.scalarKey(arena.member(map, position).key, budget: &budget) { literals[key] = position }
      }
      indexes[index].literals = literals
    }
    // Hashing the literal reads all of it, as comparing it would (design §6.13).
    switch literal.key {
    case .text(let bytes), .bytes(let bytes): try budget.charge(bytes: bytes.count)
    default: break
    }
    return indexes[index].literals![literal.key]
  }

  /// Starts matching the members of `map` against `group`.
  private mutating func openMap(_ map: ItemID, _ group: GroupID) throws(CDDLValidationError) {
    let count = arena.memberCount(map)!
    let index: Int32
    if let known = indexOf[map] {
      index = known
    } else {
      // A step for each 64 members of the map's flags, as for bytes.
      try budget.charge(bytes: Int(count))
      index = Int32(indexes.count)
      indexes.append(MapIndex(count: Int(count)))
      indexOf[map] = index
    }
    let order = program.keyOrderNeeded[Int(group)] ? try keyOrder(map, index) : nil
    generation += 1
    maps.append(MapState(map: map, index: index, order: order, count: count, generation: generation))
  }

  /// The members of `map` in the RFC 8949 §4.2.1 order of their keys, sorted once per map item (design §6.4.3): a
  /// step for each 16 bytes of encoding, and m·log m for the comparisons. A key deeper than ``Budget/depth`` throws
  /// ``CDDLLimit/depth`` before it is encoded, since the encoder recurses.
  private mutating func keyOrder(_ map: ItemID, _ index: Int32) throws(CDDLValidationError) -> [Int32] {
    if let order = indexes[Int(index)].keyOrder { return order }
    let count = arena.memberCount(map)!
    var encodings: [[UInt8]] = []
    for position in 0..<count {
      let (key, value) = arena.member(map, position)
      guard arena.height[Int(key)] <= budget.depth else { throw .limitExceeded(.depth) }
      // The key's items come before its value's, in pre-order: at most a 9-byte head and the string for each.
      var size = 0
      for id in Int(key)..<Int(value) {
        switch arena.value[id] {
        case .bytes(let bytes): size += 9 + bytes.count
        case .text(let text): size += 9 + text.utf8.count
        default: size += 9
        }
      }
      try budget.charge((size + 15) / 16)
      // A key holds no `.raw` item (CBORMap refuses one), and its height is checked, so this does not throw.
      encodings.append(Array(try! arena.value[Int(key)].deterministicEncoding()))
    }
    try budget.charge(Int(count) * (Int32.bitWidth - count.leadingZeroBitCount))
    let order = (0..<count).sorted { encodings[Int($0)].lexicographicallyPrecedes(encodings[Int($1)]) }
    indexes[Int(index)].keyOrder = order
    return order
  }

  /// The key of the first member, in wire order, that the match of `state` left unconsumed.
  private func leftover(_ state: MapState) -> ItemID {
    let consumedBy = indexes[Int(state.index)].consumedBy
    let position = consumedBy.indices.first { consumedBy[$0] != state.generation }!
    return arena.member(state.map, Int32(position)).key
  }

  private func consumed(_ member: Int32, _ slot: Int) -> Bool {
    indexes[Int(maps[slot].index)].consumedBy[Int(member)] == maps[slot].generation
  }

  private mutating func take(_ member: Int32, _ slot: Int) throws(CDDLValidationError) {
    indexes[Int(maps[slot].index)].consumedBy[Int(member)] = maps[slot].generation
    maps[slot].taken += 1
    maps[slot].trail.append(member)
    try updateHolders(of: member, slot, by: -1)
  }

  /// Gives back every member taken since the trail was `mark` long.
  private mutating func undo(_ slot: Int, to mark: Int32) throws(CDDLValidationError) {
    while maps[slot].trail.count > mark {
      let member = maps[slot].trail.removeLast()
      indexes[Int(maps[slot].index)].consumedBy[Int(member)] = 0
      maps[slot].taken -= 1
      try updateHolders(of: member, slot, by: 1)
    }
  }

  /// Flags `member` free (`delta` 1) or consumed (-1) in every candidate list that holds it, a step for each.
  private mutating func updateHolders(of member: Int32, _ slot: Int, by delta: Int32) throws(CDDLValidationError) {
    let index = Int(maps[slot].index)
    guard indexes[index].holderGeneration[Int(member)] == maps[slot].generation else { return }
    var link = indexes[index].holderHead[Int(member)]
    while link >= 0 {
      try budget.charge(1)
      let holder = maps[slot].holders[Int(link)]
      maps[slot].lists[Int(holder.list)].add(delta, at: holder.place)
      link = holder.next
    }
  }

  private mutating func candidateList(_ node: GroupID, _ slot: Int) -> Int32 {
    if let list = maps[slot].listOf[node] { return list }
    let list = Int32(maps[slot].lists.count)
    maps[slot].lists.append(Candidates())
    maps[slot].listOf[node] = list
    return list
  }

  /// Moves the frontier of `list` past `member`, adding it when it is a candidate.
  private mutating func classify(_ member: Int32, _ list: Int32, _ slot: Int, candidate: Bool) {
    maps[slot].lists[Int(list)].frontier += 1
    guard candidate else { return }
    let place = Int32(maps[slot].lists[Int(list)].members.count)
    maps[slot].lists[Int(list)].append(member, free: !consumed(member, slot))
    let index = Int(maps[slot].index)
    let generation = maps[slot].generation
    if indexes[index].holderGeneration[Int(member)] != generation {
      indexes[index].holderGeneration[Int(member)] = generation
      indexes[index].holderHead[Int(member)] = -1
    }
    maps[slot].holders.append((list: list, place: place, next: indexes[index].holderHead[Int(member)]))
    indexes[index].holderHead[Int(member)] = Int32(maps[slot].holders.count - 1)
  }
}
