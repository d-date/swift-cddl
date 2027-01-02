import CBOR

#if canImport(FoundationEssentials)
  import FoundationEssentials
#else
  import Foundation
#endif

typealias ItemID = Int32

/// What one validation may still spend (design §6.13), counted down from ``CDDLValidationOptions`` as clamped to
/// `Int32`, so that no limit depends on the width of `Int`.
struct Budget: Sendable {
  /// Steps left.
  private(set) var steps: Int32
  /// Bytes left to decode.
  private(set) var decodedBytes: Int32
  /// ``CDDLValidationOptions/maxDepth``, for every item the validator decodes itself.
  let depth: Int32

  init(_ options: CDDLValidationOptions) {
    steps = options.stepLimit
    decodedBytes = options.decodedByteLimit
    depth = options.depthLimit
  }

  /// Spends `count` steps. Throws ``CDDLLimit/steps``, spending none, when fewer are left: a validation may take
  /// exactly `maxSteps`.
  mutating func charge(_ count: Int) throws(CDDLValidationError) {
    precondition(count >= 0, "A charge is never negative")
    guard count <= Int(steps) else { throw .limitExceeded(.steps) }
    steps -= Int32(count)
  }

  /// Spends a step for each 64 of `count` bytes started, before the work on them (design §6.13).
  mutating func charge(bytes count: Int) throws(CDDLValidationError) {
    try charge(count / 64 + (count % 64 == 0 ? 0 : 1))
  }

  /// Decodes exactly one item of `bytes` under ``depth``, once `bytes.count` is spent from ``decodedBytes``: the
  /// decoding of `.raw` items and of `.cbor` payloads. Nesting beyond ``depth`` throws ``CDDLLimit/depth``, and too
  /// few bytes left ``CDDLLimit/decodedBytes``; whether any other failure is an error or a mismatch is the caller's
  /// call.
  ///
  /// With `asSequence`, the bytes of a `.cborseq` payload: wrapped in `0x9f … 0xff` and decoded one level deeper
  /// (RFC 8610 §3.8.4, design §9), so that they decode to the array of their items, each as deep as a `.cbor`
  /// payload may be. Only `bytes.count` is spent.
  mutating func decode(_ bytes: Data, asSequence: Bool = false) throws(CDDLValidationError) -> Result<CBORValue, CBORError> {
    guard bytes.count <= Int(decodedBytes) else { throw .limitExceeded(.decodedBytes) }
    decodedBytes -= Int32(bytes.count)
    let input = asSequence ? Data([0x9F]) + bytes + Data([0xFF]) : bytes
    let maxDepth = Int(depth) + (asSequence ? 1 : 0)
    do throws(CBORError) {
      return .success(try CBORValue(decoding: input, options: CBORDecodingOptions(maxDepth: maxDepth)))
    } catch .nestingTooDeep {
      throw .limitExceeded(.depth)
    } catch {
      return .failure(error)
    }
  }
}

/// What an item of the ``Arena`` is, with the scalar it holds.
enum ItemKind: Hashable, Sendable {
  /// Major type 0.
  case uint(UInt64)
  /// Major type 1: the integer `-1 - n`.
  case nint(UInt64)
  /// Major type 2; the bytes are in ``Arena/value``.
  case bytes
  /// Major type 3; the text is in ``Arena/value``.
  case text
  /// Major type 4: the children are the elements.
  case array
  /// Major type 5: the children are key, value, key, value, … in wire order.
  case map
  /// Major type 6 with this tag number: the one child is the content.
  case tag(UInt64)
  /// Tag 2, or tag 3 when `negative`, over a byte string: a bignum (RFC 8949 §3.4.3), whose magnitude stays in its
  /// one child, the byte string. Still a tag, so it matches `#6.2(bstr)` or `#6.3(bstr)` (design §6.1, §6.11.1).
  case bignum(negative: Bool)
  /// Major type 7, a simple value 0...255, `false`, `true`, `null` and `undefined` as 20...23.
  case simple(UInt8)
  /// Major type 7, a float in any width, as binary64 bits: ``binary64Bits(of:)`` keeps a NaN's payload.
  case float(UInt64)
}

/// A value to validate, flattened into parallel arrays indexed by ``ItemID`` (design §6.1).
///
/// Flattening is iterative and costs one step per item, so no value is too deep for it, and IDs stay below
/// `Int32.max` because steps do. Items are numbered in pre-order, so a parent's ID is below its children's.
/// Nothing here calls `CBORValue`'s `==`, `hash` or `description`, which recurse.
///
/// Measuring a text item's UTF-8 is O(1) for a native string, as swift-cbor decodes, but may be O(length) for one the
/// caller bridged from an `NSString` on Darwin; like the value itself, that cost is the caller's.
struct Arena: Sendable {
  private(set) var kind: [ItemKind] = []
  /// For paths: -1 for the top-level value; for a synthetic item, the item it came from.
  private(set) var parent: [ItemID] = []
  /// Into ``links``: array elements; map members as key, value, key, value, …; a tag's content.
  private(set) var children: [Range<Int32>] = []
  private(set) var links: [ItemID] = []
  /// The item's `CBORValue`, retained, never copied; a `.raw` item's is the value its bytes decode to.
  private(set) var value: [CBORValue] = []
  /// 1 for a scalar or an empty container, else one more than its highest child: the depth that encoding the item
  /// recurses to, for the bound on map keys (design §6.4.3).
  private(set) var height: [Int32] = []
  /// Synthetic scalar items by value (design §6.1).
  private var interned: [ScalarKey: ItemID] = [:]

  /// Flattens `root` and everything in it, one step per item, and returns the ID of `root`. `parent` is -1 for the
  /// top-level value, and the item it was decoded from for a `.cbor` payload.
  ///
  /// A `.raw` item is decoded under ``Budget/depth`` and counted against ``Budget/decodedBytes``; bytes that are
  /// not one valid data item throw ``CDDLValidationError/invalidCBOR(_:)``. Every error ends the validation, so a
  /// throw leaves the arena half-built.
  mutating func append(_ root: CBORValue, parent: ItemID, budget: inout Budget) throws(CDDLValidationError) -> ItemID {
    try budget.charge(1)
    let first = ItemID(kind.count)
    // Items still to add, last first, with their parent and the slot of `links` that gets their ID. A container
    // pays for its children when it reserves their slots, so `links` never outgrows the steps.
    var pending: [(value: CBORValue, parent: ItemID, slot: Int32)] = [(root, parent, -1)]
    while let next = pending.popLast() {
      var item = next.value
      if case .raw(let raw) = item {
        switch try budget.decode(raw.bytes) {
        case .success(let decoded): item = decoded
        case .failure(let error): throw .invalidCBOR(error)
        }
      }
      let id = ItemID(kind.count)
      if next.slot >= 0 { links[Int(next.slot)] = id }
      self.parent.append(next.parent)
      value.append(item)
      height.append(1)
      var range: Range<Int32> = 0..<0
      switch item {
      case .unsigned(let n): kind.append(.uint(n))
      case .negative(let n): kind.append(.nint(n))
      case .bytes:
        kind.append(.bytes)
        // Tags 2 and 3 over a byte string are bignums (design §6.1). Set here, where a `.raw` content has been
        // decoded, rather than at the tag, where it has not.
        if next.slot >= 0, case .tag(let number) = kind[Int(next.parent)], number == 2 || number == 3 {
          kind[Int(next.parent)] = .bignum(negative: number == 3)
        }
      case .text: kind.append(.text)
      case .array(let elements):
        kind.append(.array)
        range = try reserve(elements.count, &budget)
        for index in elements.indices.reversed() {
          pending.append((elements[index], id, range.lowerBound + Int32(index)))
        }
      case .map(let map):
        kind.append(.map)
        range = try reserve(2 * map.count, &budget)
        for index in map.entries.indices.reversed() {
          let slot = range.lowerBound + 2 * Int32(index)
          pending.append((map.entries[index].value, id, slot + 1))
          pending.append((map.entries[index].key, id, slot))
        }
      case .tagged(let number, let content):
        kind.append(.tag(number))
        range = try reserve(1, &budget)
        pending.append((content, id, range.lowerBound))
      case .simple(let simple): kind.append(.simple(simple.rawValue))
      case .bool(let bool): kind.append(.simple(bool ? 21 : 20))
      case .null: kind.append(.simple(22))
      case .undefined: kind.append(.simple(23))
      case .float(let float): kind.append(.float(binary64Bits(of: float)))
      case .double(let double): kind.append(.float(double.bitPattern))
      case .raw: preconditionFailure("The decoder never yields a .raw item")
      }
      children.append(range)
    }
    // Children come after their parent, so one backward pass sees every child before its parent.
    for id in stride(from: kind.count - 1, to: Int(first), by: -1) {
      let up = Int(self.parent[id])
      height[up] = max(height[up], height[id] + 1)
    }
    return first
  }

  /// `count` slots of ``links``, paid for first.
  private mutating func reserve(_ count: Int, _ budget: inout Budget) throws(CDDLValidationError) -> Range<Int32> {
    try budget.charge(count)
    let start = Int32(links.count)
    links += repeatElement(-1, count: count)
    return start..<Int32(links.count)
  }

  /// The synthetic item for the scalar `scalar` that a control derived from `item`: a string's length, the number
  /// of a set bit, a head's argument (design §6.1). There is one item per value, so the memo applies to it; its
  /// parent is the item that first made it, so a mismatch is never reported on it (§6.8).
  mutating func intern(_ scalar: CBORValue, from item: ItemID, budget: inout Budget) throws(CDDLValidationError) -> ItemID {
    guard let key = try Self.key(scalar, &budget) else { preconditionFailure("Only scalars are interned") }
    if let id = interned[key] { return id }
    let id = try append(scalar, parent: item, budget: &budget)
    interned[key] = id
    return id
  }

  // MARK: Reading items

  /// The number of elements of an array item, or `nil` for any other item.
  func arrayCount(_ item: ItemID) -> Int32? {
    kind[Int(item)] == .array ? Int32(children[Int(item)].count) : nil
  }

  /// Element `position` of an array item.
  func element(_ array: ItemID, _ position: Int32) -> ItemID {
    links[Int(children[Int(array)].lowerBound + position)]
  }

  /// The number of members of a map item, or `nil` for any other item.
  func memberCount(_ item: ItemID) -> Int32? {
    kind[Int(item)] == .map ? Int32(children[Int(item)].count / 2) : nil
  }

  /// Member `position`, in wire order, of a map item.
  func member(_ map: ItemID, _ position: Int32) -> (key: ItemID, value: ItemID) {
    let slot = Int(children[Int(map)].lowerBound + 2 * position)
    return (links[slot], links[slot + 1])
  }

  /// The tag number and content of a tag item, bignums included; `nil` for any other item.
  func tag(_ item: ItemID) -> (number: UInt64, content: ItemID)? {
    let number: UInt64
    switch kind[Int(item)] {
    case .tag(let tag): number = tag
    case .bignum(let negative): number = negative ? 3 : 2
    default: return nil
    }
    return (number, links[Int(children[Int(item)].lowerBound)])
  }

  /// The key of a scalar item; `nil` for an array, a map or a tag. A string's key is a copy of it, which costs a step
  /// for each 64 bytes started.
  func scalarKey(_ item: ItemID, budget: inout Budget) throws(CDDLValidationError) -> ScalarKey? {
    try Self.key(value[Int(item)], &budget)
  }

  /// `ScalarKey(value)`, the copy of a string paid for first (design §6.13).
  private static func key(_ value: CBORValue, _ budget: inout Budget) throws(CDDLValidationError) -> ScalarKey? {
    switch value {
    case .bytes(let bytes): try budget.charge(bytes: bytes.count)
    case .text(let text): try budget.charge(bytes: text.utf8.count)
    default: break
    }
    return ScalarKey(value)
  }

  /// The way from the top-level value to `item`, read from the parent links (design §6.8). An item that is not among
  /// its parent's children was decoded from it.
  func path(to item: ItemID) -> CDDLPath {
    var components: [CDDLPath.Component] = []
    var current = Int(item)
    while parent[current] >= 0 {
      let up = Int(parent[current])
      let siblings = Int(children[up].lowerBound)..<Int(children[up].upperBound)
      if let slot = links[siblings].firstIndex(of: ItemID(current)) {
        let position = slot - siblings.lowerBound
        switch kind[up] {
        case .array: components.append(.index(position))
        case .map:
          let key = value[Int(links[siblings.lowerBound + position & ~1])]
          components.append(position & 1 == 0 ? .memberKey(key) : .member(key))
        case .tag(let number): components.append(.tagContent(number))
        case .bignum(let negative): components.append(.tagContent(negative ? 3 : 2))
        default: preconditionFailure("A scalar has no children")
        }
      } else {
        components.append(.decoded)
      }
      current = up
    }
    return CDDLPath(components: components.reversed())
  }

  // MARK: Value sets

  /// Whether `item` is in the value set `node` (design §6.11): `.any`, `.never`, `.majors`, `.head`, `.integers`,
  /// `.floats`, `.text`, `.bytes` or `.simple`. The matcher handles every other case. Comparing a string with a
  /// literal of the same length costs a step for each 64 bytes started.
  func scalarMatches(
    _ node: TypeNode,
    _ item: ItemID,
    in program: Program,
    budget: inout Budget
  ) throws(CDDLValidationError) -> Bool {
    let index = Int(item)
    switch node {
    case .any: return true
    case .never: return false
    case .majors(let majors): return majors & 1 << major(index) != 0
    case .head(let major, let ai):
      guard self.major(index) == major, let argument = headArgument(index) else { return false }
      return TypeNode.headArguments(ai).contains(argument)
    case .integers(let set):
      switch kind[index] {
      case .uint(let n): return set.contains(Int65(negative: false, argument: n))
      case .nint(let n): return set.contains(Int65(negative: true, argument: n))
      // A bignum whose value fits major types 0 and 1 matches no literal or range, and 0.1 sets hold no other
      // value (design §6.11.1, Q4). No float matches an integer (RFC 8610 §2.2.1).
      default: return false
      }
    case .floats(let set):
      guard case .float(let bits) = kind[index] else { return false }
      return set.contains(bits: bits)
    case .text(let string):
      guard case .text(let text) = value[index] else { return false }
      return try Self.equal(text.utf8, program.strings[Int(string)], &budget)
    case .bytes(let string):
      guard case .bytes(let bytes) = value[index] else { return false }
      return try Self.equal(bytes, program.strings[Int(string)], &budget)
    case .simple(let set):
      guard case .simple(let simple) = kind[index] else { return false }
      return set.contains(simple)
    default: preconditionFailure("\(node) is not a value set")
    }
  }

  private func major(_ index: Int) -> UInt8 {
    switch kind[index] {
    case .uint: 0
    case .nint: 1
    case .bytes: 2
    case .text: 3
    case .array: 4
    case .map: 5
    case .tag, .bignum: 6
    case .simple, .float: 7
    }
  }

  /// The argument of the item's head (RFC 8949 §3) for major types 0 to 5: the integer's, or the length.
  private func headArgument(_ index: Int) -> UInt64? {
    switch (kind[index], value[index]) {
    case (.uint(let n), _), (.nint(let n), _): n
    case (_, .bytes(let bytes)): UInt64(bytes.count)
    case (_, .text(let text)): UInt64(text.utf8.count)
    case (.array, _): UInt64(children[index].count)
    case (.map, _): UInt64(children[index].count / 2)
    default: nil
    }
  }

  private static func equal(
    _ bytes: some Collection<UInt8>,
    _ literal: [UInt8],
    _ budget: inout Budget
  ) throws(CDDLValidationError) -> Bool {
    guard bytes.count == literal.count else { return false }
    try budget.charge(bytes: literal.count)
    return bytes.elementsEqual(literal)
  }
}
