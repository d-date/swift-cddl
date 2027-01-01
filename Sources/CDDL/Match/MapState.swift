// The state of map matching (design §6.4.3, §6.4.4): what one map item shares with every match of it, what one
// match of it keeps, and the candidate lists of type-key entries.

/// What every match of one map item shares, built on first need and paid for then (design §6.4.3, §6.4.4).
///
/// A map item is matched by at most one ``MapState`` at a time: nothing a match of it checks can reach the map
/// itself again, since keys, values and what controls derive from them are other items. So the per-member flags
/// live here, marked with the generation of the match that set them, and a new match starts clean in O(1).
struct MapIndex {
  /// The members, as wire positions, in the RFC 8949 §4.2.1 order of their keys; `nil` until a map group needs it.
  var keyOrder: [Int32]?
  /// The wire position of each member with a scalar key, for maps of more than 8 members; `nil` until needed.
  var literals: [ScalarKey: Int32]?
  /// Per member: the generation of the match that has consumed it. Any other value means not consumed.
  var consumedBy: [Int32]
  /// Per member: the first of its links in ``MapState/holders``, valid for the match of ``holderGeneration``.
  var holderHead: [Int32]
  var holderGeneration: [Int32]

  init(count: Int) {
    consumedBy = Array(repeating: 0, count: count)
    holderHead = Array(repeating: -1, count: count)
    holderGeneration = Array(repeating: 0, count: count)
  }
}

/// One match of a map item against the group of a map type, while that group runs (design §6.5).
struct MapState {
  let map: ItemID
  /// Into ``Machine/indexes``.
  let index: Int32
  /// The order members are visited in, as wire positions: key order when the map group needs it (design §6.4.3),
  /// wire order when `nil`.
  let order: [Int32]?
  let count: Int32
  /// Unique to this match within one validation, never 0.
  let generation: Int32
  /// Members consumed.
  var taken: Int32 = 0
  /// Consumed members, in the order consumed: a trail length is a mark to undo to.
  var trail: [Int32] = []
  /// The candidate lists of the type-key entries, never undone (design §6.4.4).
  var lists: [Candidates] = []
  /// The list of each type-key entry node.
  var listOf: [GroupID: Int32] = [:]
  /// Links from a member to the lists that hold it, so that consuming and undoing it update them: the list, the
  /// member's place in it, and the next link of the same member.
  var holders: [(list: Int32, place: Int32, next: Int32)] = []

  /// The wire position of the member visited `rank`-th.
  func member(at rank: Int32) -> Int32 {
    order.map { $0[Int(rank)] } ?? rank
  }
}

/// The members one type-key entry node can take in one map match, in the order the match visits members (design
/// §6.4.4). Whether a member is one is a pure function of the entry and the member, so the list only grows and no
/// undo touches it; a Fenwick tree over it finds the first one not consumed in O(log k).
struct Candidates {
  /// Wire positions, in visiting order.
  private(set) var members: [Int32] = []
  /// Every member visited before this rank has been classified.
  var frontier: Int32 = 0
  /// From 1: node i sums the flags of members i - (i & -i) + 1 … i, a flag being 1 for a member not consumed.
  private var tree: [Int32] = [0]

  /// Adds the next candidate, with its flag. A Fenwick tree grows by one node in O(log k), without a rebuild.
  mutating func append(_ member: Int32, free: Bool) {
    members.append(member)
    let i = members.count
    tree.append((free ? 1 : 0) + prefix(i - 1) - prefix(i - (i & -i)))
  }

  /// Adds `delta` to the flag of the candidate at `place` in ``members``.
  mutating func add(_ delta: Int32, at place: Int32) {
    var i = Int(place) + 1
    while i < tree.count {
      tree[i] += delta
      i += i & -i
    }
  }

  /// The place in ``members`` of the first candidate not consumed, if any.
  func firstFree() -> Int32? {
    let count = members.count
    guard prefix(count) > 0 else { return nil }
    // The longest prefix whose flags are all 0.
    var place = 0
    var step = 1 << (Int.bitWidth - 1 - count.leadingZeroBitCount)
    while step > 0 {
      if place + step <= count, tree[place + step] == 0 { place += step }
      step >>= 1
    }
    return Int32(place)
  }

  private func prefix(_ end: Int) -> Int32 {
    var i = end
    var sum: Int32 = 0
    while i > 0 {
      sum += tree[i]
      i -= i & -i
    }
    return sum
  }
}
