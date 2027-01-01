/// The syntax tree of one or more sources (design §5.3): a flat arena, so that no schema, however deep, is freed or
/// compared by recursion. Nodes refer to each other by index, and a node's children are a range of ``lists``.
struct AST: Sendable {
  /// Every node; the parser appends a node after its children.
  var nodes: [Node] = []
  /// The children of every node, one contiguous range per node.
  var lists: [Int32] = []
  /// The `.rule` nodes, in source order.
  var rules: [Int32] = []
  /// Rule names, generic parameters, barewords, names in types and control operators (without their dot), each
  /// stored once.
  var names: [String] = []
  /// The values of text and byte string literals, each stored once. Text is UTF-8, compared byte by byte as CBOR
  /// compares it (design §5.1).
  var strings: [[UInt8]] = []
  /// The sources, in the order given, for spans.
  var sources: [SourceText] = []

  /// The children of `node`.
  func children(_ node: Int32) -> ArraySlice<Int32> {
    let range = nodes[Int(node)].children
    return lists[Int(range.lowerBound)..<Int(range.upperBound)]
  }

  /// Where `node` is, from its first token to its last.
  func span(of node: Int32) -> CDDLSpan {
    let node = nodes[Int(node)]
    return span(source: node.source, offsets: node.offsets)
  }

  /// `offsets` of source number `source`, with its line and column.
  func span(source: Int32, offsets: Range<Int32>) -> CDDLSpan {
    let text = sources[Int(source)]
    let offset = offsets.lowerBound
    // The last line that starts at or before `offset`.
    var low = 0
    var high = text.lineStarts.count
    while high - low > 1 {
      let middle = (low + high) / 2
      if text.lineStarts[middle] <= offset { low = middle } else { high = middle }
    }
    let lineStart = Int(text.lineStarts[low])
    let column = 1 + text.utf8[lineStart..<Int(offset)].reduce(0) { $0 + ($1 & 0xC0 == 0x80 ? 0 : 1) }
    return CDDLSpan(source: text.name, utf8Offsets: Int(offset)..<Int(offsets.upperBound), line: low + 1, column: column)
  }
}

/// One source as spans need it.
struct SourceText: Sendable {
  /// ``CDDLSource/name``.
  var name: String
  /// ``CDDLSource/text``.
  var utf8: [UInt8]
  /// The offset of the first byte of each line; the first is 0. Only LF ends a line: a CR must come before one.
  var lineStarts: [Int32]
}

/// One node of the ``AST``.
struct Node: Hashable, Sendable {
  var kind: Kind
  /// A range of ``AST/lists``.
  var children: Range<Int32>
  /// Index into ``AST/sources``.
  var source: Int32
  /// UTF-8 offsets from the node's first token to its last, in ``source``. A node whose tokens run into the next
  /// source ends at the end of its own.
  var offsets: Range<Int32>
}

/// What a node is, in the terms of RFC 9682 Appendix A. Payloads index ``AST/names`` or ``AST/strings``; a kind
/// never holds a node, which is always a child.
enum Kind: Hashable, Sendable {
  // MARK: Rules

  /// `rule`. Children: the `.parameter`s of `genericparm`, then the body: a type for a type rule, an `.entry` for a
  /// group rule. `=` makes a group rule when its right side has an occurrence indicator or is a parenthesized group
  /// (design §5.2).
  case rule(name: Int32, assignment: Assignment, isGroup: Bool)
  /// One `id` of `genericparm`. No children.
  case parameter(name: Int32)

  // MARK: Types

  /// `type` with two or more alternatives. Children: the `type1`s, in order.
  case typeChoice
  /// `type2 rangeop type2`: `..` is inclusive, `...` is not. Children: low, high.
  case range(inclusive: Bool)
  /// `type2 ctlop type2`: the operator's name, without the dot. Children: target, controller.
  case control(name: Int32)
  /// An integer literal. No children.
  case integer(IntegerLiteral)
  /// A float literal (`number` with a fraction or exponent, or `hexfloat`): the bits of the nearest binary64, ±∞ on
  /// overflow. No children.
  case float(bitPattern: UInt64)
  /// A text literal. No children.
  case text(Int32)
  /// A byte string literal, decoded: `'…'` as UTF-8 with line breaks as LF, `h'…'` and `b64'…'` as their bytes.
  /// No children.
  case bytes(Int32)
  /// `typename [genericarg]` or `groupname [genericarg]`: a reference to a rule, a parameter or a socket. Children:
  /// the `type1`s of `genericarg`, none without it.
  case name(Int32)
  /// `bareword` of a `bareword S ":"` member key. No children.
  case bareword(Int32)
  /// `"(" S type S ")"`. Children: the type.
  case parenthesized
  /// `"{" S group S "}"`. Children: the `.group`.
  case map
  /// `"[" S group S "]"`. Children: the `.group`.
  case array
  /// `"~" S typename [genericarg]`. Children: the `.name`.
  case unwrap
  /// `"&" S "(" S group S ")"` or `"&" S groupname [genericarg]`. Children: the `.group` or the `.name`.
  case enumeration
  /// `"#" "6" ["." head-number] "(" S type S ")"`. Children: the head-number type when the number is `.type`, then
  /// the content.
  case tag(HeadNumber)
  /// `"#" "7" ["." head-number]` and `"#" DIGIT ["." uint]`, including `#6` and `#6.n` without a content. The major
  /// type is the digit, 0–9 (the grammar allows 8 and 9). Children: the head-number type when the number is
  /// `.type` (`#7.<t>`), none otherwise.
  case major(UInt8, HeadNumber)
  /// `"#"`. No children.
  case any

  // MARK: Groups

  /// `group`: children are the `.sequence` of each `grpchoice`, in order; at least one.
  case group
  /// `grpchoice`: children are the `.entry`s, in order; none for an empty alternative.
  case sequence
  /// `grpent`, with its occurrence indicator (`nil` for none). Children: the key when there is one, then the value:
  /// a type, or a `.group` for `[occur S] "(" S group S ")"`. A `groupname` entry is a `.name` value.
  case entry(OccurrenceIndicator?, MemberKey)
}

/// How a rule assigns its name (RFC 9682 Appendix A, `assignt` and `assigng`).
enum Assignment: Hashable, Sendable {
  /// `=`.
  case equals
  /// `/=`: adds type choices (RFC 8610 §3.9).
  case slashEquals
  /// `//=`: adds group choices (RFC 8610 §3.9).
  case doubleSlashEquals
}

/// The value of an integer literal (design §5.1). `-0` is `.unsigned(0)`.
enum IntegerLiteral: Hashable, Sendable {
  /// 0…2^64−1.
  case unsigned(UInt64)
  /// −1−n for this n: −2^64…−1, CBOR's major type 1.
  case negative(UInt64)
  /// Beyond −2^64…2^64−1. Not a syntax error: 0.1 reports it as unsupported when it lowers the literal (design §3.1),
  /// and the digits are in the node's span.
  case outOfRange
}

/// The number after the dot of `#6`, `#7` and `#DIGIT`.
enum HeadNumber: Hashable, Sendable {
  /// No dot.
  case none
  /// `"." uint`.
  case value(UInt64)
  /// `"." "<" type ">"` (RFC 9682 §3.2): the type is the node's first child.
  case type
}

/// An occurrence indicator (RFC 8610 §3.2): `?` is 0…1, `+` is 1…, `*` is 0…, `n*m` is n…m.
struct OccurrenceIndicator: Hashable, Sendable {
  var min: UInt64
  /// `nil` when there is no upper bound.
  var max: UInt64?
}

/// The `memberkey` of an entry (RFC 9682 Appendix A).
enum MemberKey: Hashable, Sendable {
  /// No key.
  case none
  /// `type1 S "=>"`.
  case arrow
  /// `type1 S "^" S "=>"`: a cut (RFC 8610 §3.5.4).
  case cutArrow
  /// `bareword S ":"` (the key is a `.bareword`) or `value S ":"` (a literal). Always a cut (RFC 8610 §3.5.4).
  case colon
}
