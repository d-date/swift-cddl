typealias TypeID = Int32
typealias GroupID = Int32

/// The compiled schema (design §5.7): flat arrays referenced by index. A recursive rule is a cycle through `.ref`,
/// never through Swift references, so nothing here recurses when it is built, read or freed. Built once by lowering,
/// then shared through ``SchemaStorage``.
struct Program: Sendable {
  var types: [TypeNode] = []
  var groups: [GroupNode] = []
  /// The children of choices and sequences.
  var lists: [Int32] = []
  /// Per type node: where it came from.
  var typeOrigins: [Origin] = []
  /// Per group node: where it came from.
  var groupOrigins: [Origin] = []
  var spanTable: [CDDLSpan] = []
  /// Per rule of the rule table, the prelude's included: its name, for ``CDDLMismatch/rule``.
  var ruleNames: [String] = []
  /// For lookup only, never iterated: hash seeds differ from one process to the next.
  var typeRules: [String: TypeID] = [:]
  var groupRules: Set<String> = []
  var genericRules: Set<String> = []
  var root: String?
  var controls: [Control] = []
  /// The bytes of text and byte string literals: UTF-8 for text, compared byte by byte, not by `String`'s canonical
  /// equivalence.
  var strings: [[UInt8]] = []
  /// Per group node, meaningful for the group of a map: whether its members are picked in RFC 8949 §4.2.1 key order
  /// rather than wire order (design §6.4.3). Set by the static checks.
  var keyOrderNeeded: [Bool] = []

  mutating func addType(_ node: TypeNode, _ origin: Origin) -> TypeID {
    types.append(node)
    typeOrigins.append(origin)
    return TypeID(types.count - 1)
  }

  mutating func addGroup(_ node: GroupNode, _ origin: Origin) -> GroupID {
    groups.append(node)
    groupOrigins.append(origin)
    keyOrderNeeded.append(false)
    return GroupID(groups.count - 1)
  }

  /// Stores `ids`, the children of a choice or a sequence, for ``list(_:)``.
  mutating func addList(_ ids: [Int32]) -> Range<Int32> {
    let start = Int32(lists.count)
    lists += ids
    return start..<Int32(lists.count)
  }

  func list(_ range: Range<Int32>) -> ArraySlice<Int32> {
    lists[Int(range.lowerBound)..<Int(range.upperBound)]
  }

  /// The node of `id` with `.ref`s followed: what lowering made of the rule it names. Stops after as many steps as
  /// there are nodes, so a cycle of `.ref`s that the static checks have not rejected yet ends on a `.ref`.
  func resolved(_ id: TypeID) -> TypeNode {
    var node = types[Int(id)]
    var steps = 0
    while case .ref(let next) = node, steps < types.count {
      node = types[Int(next)]
      steps += 1
    }
    return node
  }

  /// The one value of `id` when it is a single literal: how a map looks up literal keys (design §6.4.4), the number
  /// `.lt .le .gt .ge` compare with, and the scalar `.eq .ne .default` compare by value (§6.9).
  func literal(_ id: TypeID) -> ScalarKey? {
    literal(of: resolved(id))
  }

  /// ``literal(_:)`` of a node whose `.ref`s are followed already.
  func literal(of node: TypeNode) -> ScalarKey? {
    switch node {
    case .integers(let set): set.single.map { .integer($0) }
    case .floats(let set): set.single.map { ScalarKey(binary64: $0.bitPattern) }
    case .text(let string): .text(strings[Int(string)])
    case .bytes(let string): .bytes(strings[Int(string)])
    case .simple(let set): set.single.map { .simple($0) }
    default: nil
    }
  }
}

/// Where a node came from, for ``CDDLMismatch``.
struct Origin: Hashable, Sendable {
  /// Index into ``Program/spanTable``; -1 in the prelude, which has no spans.
  var span: Int32
  /// Index into ``Program/ruleNames``: the rule whose instance the node belongs to.
  var rule: Int32
}

/// A type: it matches one data item or none (RFC 8610 Appendix C, `type`).
enum TypeNode: Hashable, Sendable {
  /// `#`.
  case any
  /// The empty choice, an undefined `$socket`, a range with `lower > upper`.
  case never
  /// `#0` … `#7` without a number: bit n stands for major type n.
  case majors(UInt8)
  /// `#0.n` … `#5.n` as value sets (design §6.11.3), `ai` in 0...27: see ``headArguments(_:)``.
  case head(major: UInt8, ai: UInt8)
  /// Integer literals and ranges (design §6.11.1).
  case integers(IntegerSet)
  /// Float literals and ranges, and `float16`, `float32`, `float64` (design §6.11.2).
  case floats(FloatSet)
  /// A text literal: index into ``Program/strings``.
  case text(Int32)
  /// A byte string literal: index into ``Program/strings``.
  case bytes(Int32)
  /// `#7.n` with a constant n; `false`, `true`, `null`, `undefined`.
  case simple(SimpleSet)
  /// `#7.<t>` (RFC 9682 §3.2): `t` holds one of the item's head numbers, the n for which `#7.n` matches it (design
  /// §6.11.3): a simple value's number, and 24 as well for 32...255; 25, 26 or 27 for a float whose value that
  /// width holds. Never a float's bits, which are its head's argument.
  case simpleHead(TypeID)
  /// `#6`, `#6.n`, `#6(t)`, `#6.<t>(c)`; `nil` content matches any.
  case tag(TagNumbers, content: TypeID?)
  /// Alternatives in ``Program/lists``, in PEG order, deduplicated by ID.
  case choice(Range<Int32>)
  case array(GroupID)
  case map(GroupID)
  /// A named rule instance: the point where the matcher memoises (design §6.6).
  case ref(TypeID)
  /// Index into ``Program/controls``.
  case control(Int32)
}

extension TypeNode {
  /// `#major` or `#major.n` (RFC 8610 §2.2.3, as RFC 9682 §3.2 updates it) as the value set of design §6.11.3, with
  /// `n == nil` for `#major`. `nil` where that table says `syntax`: `#8`, `#9`, and an n above 31 for major types 0
  /// to 5.
  static func representation(major: UInt8, _ n: UInt64?) -> TypeNode? {
    guard major <= 7 else { return nil }
    guard let n else { return .majors(1 << major) }
    switch major {
    case 0...5:
      switch n {
      case 0...27: return .head(major: major, ai: UInt8(n))
      case 28...30: return .never
      // Indefinite length: every string, array and map can be sent so, and no integer.
      case 31: return major <= 1 ? .never : .majors(1 << major)
      default: return nil
      }
    // The tag number is the head's argument, not its additional information (erratum 6575).
    case 6: return .tag(.value(n), content: nil)
    default:
      switch n {
      case 0...23, 32...255: return .simple(SimpleSet(UInt8(n)...UInt8(n)))
      case 24: return .simple(SimpleSet(32...255))
      case 25: return .floats(FloatSet(width: .half))
      case 26: return .floats(FloatSet(width: .single))
      case 27: return .floats(FloatSet(width: .double))
      default: return .never
      }
    }
  }

  /// The head arguments (RFC 8949 §3) that additional information `ai` of a ``head(major:ai:)`` allows: `ai` itself
  /// below 24, and what 1, 2, 4 or 8 bytes hold for 24 to 27, so `#0.24` is 0...255 (design §6.11.3).
  static func headArguments(_ ai: UInt8) -> ClosedRange<UInt64> {
    switch ai {
    case 0...23: UInt64(ai)...UInt64(ai)
    case 24: 0...0xFF
    case 25: 0...0xFFFF
    case 26: 0...0xFFFF_FFFF
    default: 0...UInt64.max
    }
  }
}

/// The tag numbers a ``TypeNode/tag(_:content:)`` allows.
enum TagNumbers: Hashable, Sendable {
  case any
  case value(UInt64)
  /// `#6.<t>` (RFC 9682 §3.2): the tag number, as an unsigned integer, matches `t`.
  case type(TypeID)
}

/// A group: it matches a run of array elements or a set of map members (RFC 8610 Appendix C, `group`).
enum GroupNode: Hashable, Sendable {
  /// One entry with its occurrence. `max == -1` is unbounded. `key == nil`: keyless.
  case entry(key: TypeID?, cut: Bool, value: TypeID, min: Int32, max: Int32)
  /// Children in ``Program/lists``, in order.
  case sequence(Range<Int32>)
  /// Alternatives in ``Program/lists``, in PEG order; `//=` plugs in file order.
  case choice(Range<Int32>)
  /// An occurrence on `(…)` or on a named group.
  case repetition(min: Int32, max: Int32, body: GroupID)
  /// A named group instance: the point where arrays memoise (design §6.6).
  case ref(GroupID)
  /// An undefined `$$socket`.
  case never
}

extension GroupNode {
  /// The empty sequence, which `0*0` makes of any group.
  static let empty = GroupNode.sequence(0..<0)

  /// `occurrence key => value`, or `occurrence value` with `key == nil`.
  static func entry(key: TypeID?, cut: Bool, value: TypeID, occurrence: Occurrence) -> GroupNode {
    switch occurrence {
    case .never: .never
    case .empty: .empty
    case .bounds(let min, let max): .entry(key: key, cut: cut, value: value, min: min, max: max)
    }
  }

  /// `occurrence (body)`, or `occurrence name` for a named group.
  static func repetition(_ occurrence: Occurrence, body: GroupID) -> GroupNode {
    switch occurrence {
    case .never: .never
    case .empty: .empty
    case .bounds(let min, let max): .repetition(min: min, max: max, body: body)
    }
  }
}

/// An occurrence indicator `n*m` (RFC 8610 §3.2), normalised for group nodes (design §5.7).
enum Occurrence: Hashable, Sendable {
  /// `n > m`: no number of occurrences fits.
  case never
  /// `m == 0`: the empty sequence (RFC 8610 §3.2, DT-14).
  case empty
  /// Both bounds clamped to `Int32.max`; `max == -1` is unbounded. An item ID is an `Int32`, so no container holds
  /// `Int32.max` elements and clamping changes no verdict.
  case bounds(min: Int32, max: Int32)

  /// `min*max`, with `max == nil` for no upper bound: `?` is `0*1`, `*` is `0*nil`, `+` is `1*nil`. The bounds are
  /// compared as read, before clamping, so `2147483648*2147483647` is ``never`` on every platform.
  init(min: UInt64, max: UInt64?) {
    if let max, min > max {
      self = .never
    } else if max == 0 {
      self = .empty
    } else {
      self = .bounds(min: Int32(clamping: min), max: max.map { Int32(clamping: $0) } ?? -1)
    }
  }
}

/// A control operator of RFC 8610 §3.8 on a target (design §6.9): the 0.1 set, all of §3.8 except `.regexp`.
///
/// Lowering folds a constant controller into one value-set node (design §5.6), so ``Program/literal(_:)`` of
/// ``controller`` is the number `.lt .le .gt .ge` need and the scalar `.eq .ne .default` compare by value, and
/// ``Program/resolved(_:)`` of it is the ``TypeNode/integers(_:)`` that `.size` needs for a uint target.
struct Control: Hashable, Sendable {
  /// The operator, named as in the schema without its dot.
  enum Operator: String, Hashable, Sendable {
    case size
    case bits
    case cbor
    case cborseq
    case and
    case within
    case lt
    case le
    case gt
    case ge
    case eq
    case ne
    case `default`
  }

  var op: Operator
  var target: TypeID
  var controller: TypeID
}

/// The key of a memo entry (design §6.6): a type `.ref` node and an item, or a group `.ref` node, an array item and
/// a position in it. Fixed-width fields rather than `node << 32 | item`, which collapses into `item` where `Int` has
/// 32 bits. Type and group IDs are separate index spaces (§5.7), so type and group memos need separate tables.
struct MemoKey: Hashable, Sendable {
  let node: Int32
  let item: Int32
  var position: Int32 = 0
}
