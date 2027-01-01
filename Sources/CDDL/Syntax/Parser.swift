// The parser of design §5.2: RFC 9682 Appendix A read as a PEG (RFC 8610 Appendix A), one token of lookahead, and
// an explicit stack of frames instead of recursion, so nesting costs heap in proportion to the source and never
// machine stack.
//
// The PEG backtracks in four places; each is replaced by lookahead or by a cover that gives the same result:
// 1. `memberkey` (design §5.2): the entry's first `type1` is read once, then `^`, `=>` or `:` after it says whether
//    it was a key. Only a bare name or a literal is a key before `:`.
// 2. `"(" S type S ")"` against `"(" S group S ")"` (design §5.2): `( … )` is read once as a group, the cover. It is
//    a parenthesized type when it holds one alternative of one entry with no occurrence, no key and no comma, whose
//    value is a type; otherwise a group.
// 3. `rule` (design §5.2): the right side of `=` is read as one entry. With an occurrence indicator it is a group
//    rule, except `n*…`, where the type alternative commits to the number `n` and then fails. With a key and no
//    occurrence indicator it is a syntax error, as the PEG's commitment to `g = x` is. A cover that is a group makes
//    a group rule; a type makes a type rule.
// 4. `#6` and `#6.n` before `(`: when the parenthesized part is a group, the tag alternative fails and
//    `"#" DIGIT ["." uint]` matches instead, leaving the group to be the next entry: `[#6.5(a: int)]` is
//    `[#6.5, (a: int)]`. The group read as the cover is kept for that entry, so nothing is read twice. (The design
//    lists the first three; it is silent on this one.)
//
// `occur = [uint] "*" [uint]` is one token in design §5.1, but only a grpent starts with it: after a key, an
// occurrence, "/" or an operator the PEG reads the `uint` as the type and `"*" [uint]` as the next entry's
// occurrence (`[x: 1*2 int]` is `[x: 1, *2 int]`). So the lexer reads the two apart, and a grpent joins them.

extension AST {
  /// Parses `sources` as one specification, in order, with a line break between each (``CDDLSchema``). A rule may go
  /// on from one source into the next, but a token, such as a string literal, ends in its source.
  init(parsing sources: [CDDLSource]) throws(CDDLSchemaError) {
    var lexer = Lexer()
    var lexError: CDDLSchemaError?
    do throws(CDDLSchemaError) {
      for source in sources { try lexer.lex(source) }
    } catch {
      lexError = error
    }
    // After a lexical error, the tokens before it end the input, so a syntax error before it comes first (design §7).
    lexer.finish()
    var parser = Parser(ast: lexer.ast, tokens: lexer.tokens, lexError: lexError)
    try parser.parse()
    if let lexError { throw lexError }
    self = parser.ast
  }
}

private struct Parser {
  var ast: AST
  let tokens: [Token]
  var position = 0
  /// What is left to do, innermost last.
  var stack: [Frame] = []
  /// The children of the nodes being built, innermost last: each frame that collects children remembers where its
  /// own start.
  var scratch: [Int32] = []
  /// The node the last finished construct built.
  var result: Int32 = -1
  /// Case 4 of the file comment: a group already read at token `token`, whose `)` is at `end - 1`.
  var readGroup: (token: Int, node: Int32, end: Int)?
  /// The error that ended lexing early: the ``TokenKind/end`` token stands where it is.
  let lexError: CDDLSchemaError?

  init(ast: AST, tokens: [Token], lexError: CDDLSchemaError?) {
    self.ast = ast
    self.tokens = tokens
    self.lexError = lexError
  }

  // MARK: Frames

  enum Frame {
    /// Reads a `type`, `type1`, `type2` or `grpent`.
    case type, type1, type2
    case entry(commitsToType: Bool)
    /// After a `type1` of a `type`: the alternatives so far are `scratch[base...]`.
    case afterAlternative(base: Int, first: Int)
    /// After the `type2` that starts a `type1`.
    case afterType2(first: Int)
    /// After the second operand of a range or a control.
    case afterOperand(Kind, first: Int)
    /// After a `type1` of a `genericarg`: the arguments so far are `scratch[base...]`. `wrapper` is the `~` or `&`
    /// before the name, with its token.
    case afterArgument(name: Int32, base: Int, first: Int, wrapper: (Kind, first: Int)?)
    /// After the `type1` that starts an entry: decides whether it is a key.
    case afterEntryStart(OccurrenceIndicator?, first: Int, typeFirst: Int)
    /// After the value of an entry, whose key, if any, is `key`.
    case afterEntryValue(OccurrenceIndicator?, MemberKey, key: Int32, first: Int)
    /// In a group, before an entry, `//` or the closer.
    case group(GroupFrame)
    /// After an entry of a group.
    case afterGroupEntry(GroupFrame)
    /// After the type of `#6.<type>` or `#7.<type>`.
    case afterHeadNumber(major: UInt8, first: Int)
    /// After the right side of a rule: its parameters are `scratch[base...]`.
    case afterRule(name: Int32, Assignment, first: Int, base: Int)
  }

  /// A group being read: `{…}`, `[…]`, `&(…)` or a cover.
  struct GroupFrame {
    var use: GroupUse
    /// The opening token.
    var first: Int
    /// The finished alternatives are `scratch[base..<sequenceBase]`, the entries of this one `scratch[sequenceBase...]`.
    var base: Int
    var sequenceBase: Int
    /// The first token of this alternative.
    var sequenceFirst: Int
    /// Whether a comma came after an entry.
    var hasComma = false
  }

  enum GroupUse {
    case map, array
    /// `&(…)`, whose `&` is token `first`.
    case enumeration(first: Int)
    /// A cover where a type is needed.
    case type
    /// A cover that starts an entry at token `first`.
    case entry(OccurrenceIndicator?, first: Int)
    /// A cover after `#6` at token `first`.
    case tag(HeadNumber, numberType: Int32?, first: Int)
  }

  // MARK: Rules

  mutating func parse() throws(CDDLSchemaError) {
    while tokens[position].kind != .end {
      try startRule()
      while let frame = stack.popLast() { try resume(frame) }
    }
  }

  /// `typename [genericparm] S assignt S type / groupname [genericparm] S assigng S grpent`.
  private mutating func startRule() throws(CDDLSchemaError) {
    let first = position
    guard case .name(let name) = tokens[position].kind else { throw expected("a rule name") }
    position += 1
    let base = scratch.count
    if tokens[position].kind == .punctuation(.less), !tokens[position].spaced {
      position += 1
      repeat {
        guard case .name(let parameter) = tokens[position].kind else { throw expected("a generic parameter name") }
        position += 1
        scratch.append(node(.parameter(name: parameter), from: position - 1))
      } while take(.comma)
      guard take(.greater) else { throw expected("\",\" or \">\"") }
    }
    switch tokens[position].kind {
    case .punctuation(.equals):
      stack.append(.afterRule(name: name, .equals, first: first, base: base))
      stack.append(.entry(commitsToType: true))
    case .punctuation(.slashEquals):
      stack.append(.afterRule(name: name, .slashEquals, first: first, base: base))
      stack.append(.type)
    case .punctuation(.doubleSlashEquals):
      stack.append(.afterRule(name: name, .doubleSlashEquals, first: first, base: base))
      stack.append(.entry(commitsToType: false))
    default:
      throw expected("\"=\", \"/=\" or \"//=\"")
    }
    position += 1
  }

  private mutating func finishRule(name: Int32, _ assignment: Assignment, first: Int, base: Int) throws(CDDLSchemaError) {
    var body = result
    var isGroup = assignment == .doubleSlashEquals
    if assignment == .equals, case .entry(let occurrence, let key) = ast.nodes[Int(body)].kind {
      let value = ast.children(body).last!
      if occurrence != nil || ast.nodes[Int(value)].kind == .group {
        isGroup = true
      } else if key != .none {
        throw CDDLSchemaError(diagnostics: [
          CDDLDiagnostic(
            code: .syntax,
            message:
              "This reads as the type rule \(ast.names[Int(name)]) = … and cannot go on with a key (RFC 8610 Appendix A); parenthesize the group: \(ast.names[Int(name)]) = (…)",
            span: ast.span(of: body)
          )
        ])
      } else {
        body = unwrapEntry(body)
      }
    }
    scratch.append(body)
    result = node(.rule(name: name, assignment: assignment, isGroup: isGroup), from: first, children: base)
    ast.rules.append(result)
  }

  // MARK: Dispatch

  private mutating func resume(_ frame: Frame) throws(CDDLSchemaError) {
    switch frame {
    case .type:
      stack.append(.afterAlternative(base: scratch.count, first: position))
      stack.append(.type1)
    case .type1:
      stack.append(.afterType2(first: position))
      stack.append(.type2)
    case .type2:
      try startType2()
    case .entry(let commitsToType):
      try startEntry(commitsToType: commitsToType)
    case .afterAlternative(let base, let first):
      scratch.append(result)
      if take(.slash) {
        stack.append(frame)
        stack.append(.type1)
      } else if scratch.count - base == 1 {
        result = scratch.removeLast()
      } else {
        result = node(.typeChoice, from: first, children: base)
      }
    case .afterType2(let first):
      let kind: Kind
      switch tokens[position].kind {
      case .punctuation(.inclusiveRange): kind = .range(inclusive: true)
      case .punctuation(.exclusiveRange): kind = .range(inclusive: false)
      case .control(let name): kind = .control(name: name)
      default: return
      }
      position += 1
      scratch.append(result)
      stack.append(.afterOperand(kind, first: first))
      stack.append(.type2)
    case .afterOperand(let kind, let first):
      scratch.append(result)
      result = node(kind, from: first, children: scratch.count - 2)
    case .afterArgument(let name, let base, let first, let wrapper):
      scratch.append(result)
      if take(.comma) {
        stack.append(frame)
        stack.append(.type1)
        return
      }
      guard take(.greater) else { throw expected("\",\" or \">\"") }
      result = node(.name(name), from: first, children: base)
      if let wrapper { result = node(wrapper.0, from: wrapper.first, child: result) }
    case .afterEntryStart(let occurrence, let first, let typeFirst):
      try continueEntry(occurrence, first: first, typeFirst: typeFirst)
    case .afterEntryValue(let occurrence, let key, let keyNode, let first):
      if keyNode >= 0 { scratch.append(keyNode) }
      scratch.append(result)
      result = node(.entry(occurrence, key), from: first, children: scratch.count - (keyNode >= 0 ? 2 : 1))
    case .group(let group):
      try continueGroup(group)
    case .afterGroupEntry(var group):
      scratch.append(result)
      if take(.comma) { group.hasComma = true }
      try continueGroup(group)
    case .afterHeadNumber(let major, let first):
      let numberType = result
      guard !tokens[position].spaced, take(.greater) else {
        throw expected("\">\" right after the type: head-number = \"<\" type \">\" has no S (RFC 9682 Appendix A)")
      }
      if major == 7 {
        result = node(.major(7, .type), from: first, child: numberType)
        return
      }
      guard tokens[position].kind == .punctuation(.openParenthesis), !tokens[position].spaced else {
        throw expected("\"(\" right after \">\": #6.<…> needs a content (RFC 9682 §3.2)")
      }
      position += 1
      startGroup(.tag(.type, numberType: numberType, first: first))
    case .afterRule(let name, let assignment, let first, let base):
      try finishRule(name: name, assignment, first: first, base: base)
    }
  }

  // MARK: Types

  /// `type2`.
  private mutating func startType2() throws(CDDLSchemaError) {
    let first = position
    switch tokens[position].kind {
    case .integer(let value, _):
      position += 1
      result = node(.integer(value), from: first)
    case .float(let bits):
      position += 1
      result = node(.float(bitPattern: bits), from: first)
    case .text(let string):
      position += 1
      result = node(.text(string), from: first)
    case .bytes(let string):
      position += 1
      result = node(.bytes(string), from: first)
    case .name(let name):
      position += 1
      startName(name, first: first, wrapper: nil)
    case .punctuation(.tilde):
      position += 1
      try startWrappedName(.unwrap, first: first)
    case .punctuation(.ampersand):
      position += 1
      if take(.openParenthesis) {
        startGroup(.enumeration(first: first))
      } else {
        try startWrappedName(.enumeration, first: first)
      }
    case .punctuation(.openParenthesis):
      position += 1
      startGroup(.type)
    case .punctuation(.openBrace):
      position += 1
      startGroup(.map)
    case .punctuation(.openBracket):
      position += 1
      startGroup(.array)
    case .hash(let major, let number):
      position += 1
      guard let major else {
        result = node(.any, from: first)
        return
      }
      if number == .type {
        // The lexer ends `#6.` and `#7.` right before `<`.
        position += 1
        guard !tokens[position].spaced else {
          throw expected("a type right after \"<\": head-number = \"<\" type \">\" has no S (RFC 9682 Appendix A)")
        }
        stack.append(.afterHeadNumber(major: major, first: first))
        stack.append(.type)
      } else if major == 6, tokens[position].kind == .punctuation(.openParenthesis), !tokens[position].spaced {
        position += 1
        startGroup(.tag(number, numberType: nil, first: first))
      } else {
        result = node(.major(major, number), from: first)
      }
    default:
      throw expected("a type")
    }
  }

  /// `typename [genericarg]`, right after the name.
  private mutating func startName(_ name: Int32, first: Int, wrapper: (Kind, first: Int)?) {
    if tokens[position].kind == .punctuation(.less), !tokens[position].spaced {
      position += 1
      stack.append(.afterArgument(name: name, base: scratch.count, first: first, wrapper: wrapper))
      stack.append(.type1)
      return
    }
    result = node(.name(name), from: first)
    if let wrapper { result = node(wrapper.0, from: wrapper.first, child: result) }
  }

  /// `"~" S typename [genericarg]` or `"&" S groupname [genericarg]`, right after the `~` or `&`.
  private mutating func startWrappedName(_ kind: Kind, first: Int) throws(CDDLSchemaError) {
    guard case .name(let name) = tokens[position].kind else { throw expected("a rule name") }
    position += 1
    startName(name, first: position - 1, wrapper: (kind, first))
  }

  // MARK: Entries

  /// `grpent`.
  private mutating func startEntry(commitsToType: Bool) throws(CDDLSchemaError) {
    let first = position
    var occurrence: OccurrenceIndicator?
    if case .integer(let min, beforeStar: true) = tokens[position].kind, case .occurrence(let star) = tokens[position + 1].kind {
      // `uint "*" [uint]`: the file comment.
      position += 1
      if commitsToType {
        throw expected("a rule name: the type alternative of the rule takes the number before \"*\" (RFC 8610 Appendix A); parenthesize the group")
      }
      guard case .unsigned(let min) = min else {
        let token = tokens[first]
        throw CDDLSchemaError(diagnostics: [
          CDDLDiagnostic(
            code: .unsupported,
            message: "\(text(of: token)) does not fit in 64 bits, which this version needs here",
            span: ast.span(source: token.source, offsets: token.start..<token.end)
          )
        ])
      }
      occurrence = OccurrenceIndicator(min: min, max: star.max)
      position += 1
    } else if case .occurrence(let value) = tokens[position].kind {
      occurrence = value
      position += 1
    }
    if let group = readGroup, group.token == position {
      readGroup = nil
      position = group.end
      result = node(.entry(occurrence, .none), from: first, child: group.node)
      return
    }
    if take(.openParenthesis) {
      startGroup(.entry(occurrence, first: first))
      return
    }
    stack.append(.afterEntryStart(occurrence, first: first, typeFirst: position))
    stack.append(.type1)
  }

  /// After the first `type1` of an entry, in `result`: `memberkey` (case 1 of the file comment).
  private mutating func continueEntry(_ occurrence: OccurrenceIndicator?, first: Int, typeFirst: Int) throws(CDDLSchemaError) {
    let key: MemberKey
    switch tokens[position].kind {
    case .punctuation(.caret):
      position += 1
      guard take(.arrow) else { throw expected("\"=>\" after \"^\"") }
      key = .cutArrow
    case .punctuation(.arrow):
      position += 1
      key = .arrow
    case .punctuation(.colon):
      switch ast.nodes[Int(result)].kind {
      case .name(let name) where ast.nodes[Int(result)].children.isEmpty:
        ast.nodes[Int(result)].kind = .bareword(name)
      case .integer, .float, .text, .bytes:
        break
      default:
        throw expected("\",\" or the end of the group: only a name or a literal can be a key before \":\"")
      }
      position += 1
      key = .colon
    default:
      // Not a key: the `type1` starts the entry's type.
      stack.append(.afterEntryValue(occurrence, .none, key: -1, first: first))
      stack.append(.afterAlternative(base: scratch.count, first: typeFirst))
      return
    }
    stack.append(.afterEntryValue(occurrence, key, key: result, first: first))
    stack.append(.type)
  }

  // MARK: Groups

  /// `group` up to its closer, after the opener.
  private mutating func startGroup(_ use: GroupUse) {
    let frame = GroupFrame(use: use, first: position - 1, base: scratch.count, sequenceBase: scratch.count, sequenceFirst: position)
    stack.append(.group(frame))
  }

  /// `grpchoice = *(grpent optcom)` and `group = grpchoice *(S "//" S grpchoice)`.
  private mutating func continueGroup(_ group: GroupFrame) throws(CDDLSchemaError) {
    var group = group
    switch tokens[position].kind {
    case .occurrence, .integer, .float, .text, .bytes, .name, .hash,
      .punctuation(.openParenthesis), .punctuation(.openBrace), .punctuation(.openBracket), .punctuation(.tilde),
      .punctuation(.ampersand):
      stack.append(.afterGroupEntry(group))
      stack.append(.entry(commitsToType: false))
    case .punctuation(.doubleSlash):
      scratch.append(node(.sequence, from: group.sequenceFirst, children: group.sequenceBase))
      position += 1
      group.sequenceBase = scratch.count
      group.sequenceFirst = position
      stack.append(.group(group))
    default:
      let closer: Punctuation
      switch group.use {
      case .map: closer = .closeBrace
      case .array: closer = .closeBracket
      default: closer = .closeParenthesis
      }
      guard tokens[position].kind == .punctuation(closer) else {
        throw expected("an entry, \",\", \"//\" or \"\(closer == .closeBrace ? "}" : closer == .closeBracket ? "]" : ")")\"")
      }
      try finishGroup(group)
    }
  }

  /// At the closer of `group`.
  private mutating func finishGroup(_ group: GroupFrame) throws(CDDLSchemaError) {
    let cover: Bool
    switch group.use {
    case .map, .array, .enumeration: cover = false
    case .type, .entry, .tag: cover = true
    }
    // Case 2 of the file comment: a cover of one plain entry whose value is a type is a parenthesized type.
    if cover, group.base == group.sequenceBase, scratch.count == group.base + 1, !group.hasComma,
      case .entry(nil, .none) = ast.nodes[Int(scratch[group.base])].kind,
      ast.nodes[Int(ast.children(scratch[group.base]).last!)].kind != .group
    {
      position += 1
      let value = unwrapEntry(scratch.removeLast())
      switch group.use {
      case .entry(let occurrence, let first):
        result = node(.parenthesized, from: group.first, child: value)
        stack.append(.afterEntryStart(occurrence, first: first, typeFirst: group.first))
        stack.append(.afterType2(first: group.first))
      case .tag(let number, let numberType, let first):
        if let numberType { scratch.append(numberType) }
        scratch.append(value)
        result = node(.tag(number), from: first, children: scratch.count - (numberType == nil ? 1 : 2))
      default:
        result = node(.parenthesized, from: group.first, child: value)
      }
      return
    }
    scratch.append(node(.sequence, from: group.sequenceFirst, children: group.sequenceBase))
    position += 1
    let node = node(.group, from: group.first, children: group.base)
    switch group.use {
    case .map:
      result = self.node(.map, from: group.first, child: node)
    case .array:
      result = self.node(.array, from: group.first, child: node)
    case .enumeration(let first):
      result = self.node(.enumeration, from: first, child: node)
    case .entry(let occurrence, let first):
      result = self.node(.entry(occurrence, .none), from: first, child: node)
    case .tag(let number, nil, let first):
      // Case 4 of the file comment.
      readGroup = (token: group.first, node: node, end: position)
      position = group.first
      result = self.node(.major(6, number), from: first)
    case .type, .tag:
      throw CDDLSchemaError(diagnostics: [
        CDDLDiagnostic(code: .syntax, message: "A group is here where a type is needed (RFC 9682 Appendix A, type2)", span: ast.span(of: node))
      ])
    }
  }

  // MARK: Nodes

  /// Appends a node from token `first` to the last token read, whose children are `scratch[base...]`, which it
  /// removes.
  private mutating func node(_ kind: Kind, from first: Int, children base: Int) -> Int32 {
    let start = Int32(ast.lists.count)
    ast.lists.append(contentsOf: scratch[base...])
    scratch.removeSubrange(base...)
    return node(kind, from: first, lists: start..<Int32(ast.lists.count))
  }

  private mutating func node(_ kind: Kind, from first: Int, child: Int32) -> Int32 {
    ast.lists.append(child)
    return node(kind, from: first, lists: Int32(ast.lists.count - 1)..<Int32(ast.lists.count))
  }

  private mutating func node(_ kind: Kind, from first: Int, lists: Range<Int32> = 0..<0) -> Int32 {
    let token = tokens[first]
    var end = token.start
    if position > first {
      let last = tokens[position - 1]
      end = last.source == token.source ? last.end : Int32(ast.sources[Int(token.source)].utf8.count)
    }
    ast.nodes.append(Node(kind: kind, children: lists, source: token.source, offsets: token.start..<end))
    return Int32(ast.nodes.count - 1)
  }

  /// The value of `entry`, a keyless entry that is the last node, which it removes.
  private mutating func unwrapEntry(_ entry: Int32) -> Int32 {
    precondition(Int(entry) == ast.nodes.count - 1 && ast.nodes[Int(entry)].children.count == 1)
    let value = ast.lists.removeLast()
    ast.nodes.removeLast()
    return value
  }

  // MARK: Tokens

  private mutating func take(_ punctuation: Punctuation) -> Bool {
    guard tokens[position].kind == .punctuation(punctuation) else { return false }
    position += 1
    return true
  }

  /// The syntax error at the current token, or the lexical error there.
  private func expected(_ what: String) -> CDDLSchemaError {
    let token = tokens[position]
    if token.kind == .end, let lexError { return lexError }
    let found = token.kind == .end ? "the end of the source" : "\"\(text(of: token).prefix(40))\""
    let span = ast.span(source: token.source, offsets: token.start..<token.end)
    return CDDLSchemaError(diagnostics: [CDDLDiagnostic(code: .syntax, message: "Expected \(what), found \(found)", span: span)])
  }

  private func text(of token: Token) -> String {
    String(decoding: ast.sources[Int(token.source)].utf8[Int(token.start)..<Int(token.end)], as: UTF8.self)
  }
}
