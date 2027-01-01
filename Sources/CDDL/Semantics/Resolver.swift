// Name resolution (design §5.4): the rule table with its plugs and duplicate rules, and the check that every name in
// every rule is defined. Every pass is a loop over rules or over an explicit stack; none recurses.

/// One name of the specification as its rules define it (RFC 8610 Appendix C, `rule`).
struct RuleEntry {
  var name: String
  /// The generic parameters (RFC 8610 §3.10); empty for most rules.
  var parameters: [String]
  /// The `=` rule node, if any.
  var definition: Int32?
  /// The `/=` and `//=` rule nodes, in the order of the sources (RFC 8610 Appendix C, item 2).
  var plugs: [Int32] = []
  /// The first rule node of the name, in the specification unless the name is the prelude's alone: where
  /// diagnostics about the name point.
  var first: Int32
}

/// The state of reading one specification, from the rule table to the IR (design §5.4–§5.6). Lowering.swift has the
/// rest.
struct Compiler {
  /// The specification's sources, then the prelude's (RFC 8610 Appendix D: the prelude follows the specification).
  var ast: AST
  /// `ast.rules` before this index are the specification's.
  let userRuleCount: Int
  /// Sources from this index on are the prelude's, whose nodes have no span in the IR.
  let preludeSource: Int32
  /// ``CDDLSchemaOptions/nodeLimit``.
  let nodeLimit: Int32
  var rules: [RuleEntry] = []
  /// For lookup only, never iterated.
  var ruleIndex: [String: Int32] = [:]
  /// Per AST node: whether it mentions a generic parameter of its rule, so that its meaning depends on the instance
  /// (design §5.5).
  var mentionsParameter: [Bool] = []
  /// Per AST node: the index of the parameter of its rule that it names, or -1.
  var parameterIndex: [Int32] = []

  var instances: [Instance] = []
  var instanceIDs: [InstanceKey: Int32] = [:]
  /// Per rule: its first instance, the scope of every argument that mentions no parameter of the rule.
  var canonical: [Int32] = []
  var program = Program()
  /// IR nodes, list slots and instances allocated, against ``nodeLimit``.
  var used = 0
  /// The instances whose right sides lowering still owes a placeholder, in the order they were first needed.
  var jobs: [Job] = []
  /// AST nodes with a span in ``Program/spanTable``, by index.
  var spanNodes: [Int32] = []
  var spanIndices: [Int32: Int32] = [:]
  /// Bareword keys as text strings in ``Program/strings``, by name.
  var barewords: [Int32: Int32] = [:]
  /// Per instance with a placeholder for `&`: the values of its entries, and `-1 - instance` for each group it names
  /// (``Mode/entryValues``). For lookup only.
  var entryValues: [Int32: [Int32]] = [:]
  /// Links of alias chains that ``kind(of:)`` and `terminal(of:)` have followed, for the tests: each instance's at
  /// most once in each, which keeps reading linear in the rules (design §6.13 item 4).
  var aliasSteps = 0
  /// The node of the specification that lowering works for, at first its first rule: a diagnostic at a node of the
  /// prelude, which has no span (design §5.6), points here. Only ``CDDLDiagnostic/Code/limitExceeded`` can be one.
  var blame: Int32

  init(_ ast: AST, nodeLimit: Int32) {
    var merged = ast
    blame = ast.rules.first ?? 0
    userRuleCount = ast.rules.count
    preludeSource = Int32(ast.sources.count)
    merged.append(AST.prelude)
    self.ast = merged
    self.nodeLimit = nodeLimit
    program.strings = merged.strings
  }

  // MARK: Rules (design §5.4 items 1 and 2)

  /// Reads the rules in order, the prelude last. A second `=` must repeat the first structurally, and may not follow a
  /// plug (RFC 8610 Appendix C, `assignt`); a plug adds to the rule in file order. Since the prelude comes last, a
  /// specification cannot redefine or plug a prelude name (DT-15, DT-26).
  mutating func collectRules() throws(CDDLSchemaError) {
    for (position, node) in ast.rules.enumerated() {
      guard case .rule(let nameID, let assignment, _) = ast.nodes[Int(node)].kind else { continue }
      let name = ast.names[Int(nameID)]
      let parameters = ast.children(node).dropLast().map(parameterName)
      guard let index = ruleIndex[name] else {
        if assignment != .equals, !parameters.isEmpty { throw genericPlug(name, at: node) }
        ruleIndex[name] = Int32(rules.count)
        let isPlug = assignment != .equals
        rules.append(RuleEntry(name: name, parameters: parameters, definition: isPlug ? nil : node, plugs: isPlug ? [node] : [], first: node))
        continue
      }
      let rule = rules[Int(index)]
      // A prelude rule has no span of its own: blame the specification's rule it collides with.
      let blamed = position < userRuleCount ? node : rule.first
      let prelude = position < userRuleCount ? "" : ", a prelude name that a specification cannot redefine or extend (RFC 8610 Appendix D)"
      if assignment == .equals {
        if !rule.plugs.isEmpty {
          throw diagnostic(.duplicateRule, "\(name) is already defined by /= or //=, so = cannot define it again (RFC 8610 Appendix C)\(prelude)", span: nameSpan(ofRule: blamed))
        }
        if !sameRule(rule.definition!, node) {
          throw diagnostic(.duplicateRule, "\(name) is already defined with another expression (RFC 8610 Appendix C)\(prelude)", span: nameSpan(ofRule: blamed))
        }
      } else {
        if !parameters.isEmpty || !rule.parameters.isEmpty { throw genericPlug(name, at: blamed) }
        rules[Int(index)].plugs.append(node)
      }
    }
  }

  private func genericPlug(_ name: String, at node: Int32) -> CDDLSchemaError {
    diagnostic(.unsupported, "This version cannot plug the generic rule \(name) (design §5.4)", span: nameSpan(ofRule: node))
  }

  /// Whether two rule nodes are the same up to positions, spacing and comments (DT-15): names compare as text, literals
  /// as bytes.
  private func sameRule(_ a: Int32, _ b: Int32) -> Bool {
    var pairs = [(a, b)]
    while let (x, y) = pairs.popLast() {
      let (p, q) = (ast.nodes[Int(x)], ast.nodes[Int(y)])
      guard sameKind(p.kind, q.kind), p.children.count == q.children.count else { return false }
      pairs += zip(ast.children(x), ast.children(y))
    }
    return true
  }

  private func sameKind(_ a: Kind, _ b: Kind) -> Bool {
    switch (a, b) {
    case (.rule(let x, let p, let g), .rule(let y, let q, let h)):
      return ast.names[Int(x)] == ast.names[Int(y)] && p == q && g == h
    case (.parameter(let x), .parameter(let y)), (.control(let x), .control(let y)), (.name(let x), .name(let y)),
      (.bareword(let x), .bareword(let y)):
      return ast.names[Int(x)] == ast.names[Int(y)]
    case (.text(let x), .text(let y)), (.bytes(let x), .bytes(let y)):
      return ast.strings[Int(x)] == ast.strings[Int(y)]
    default:
      return a == b
    }
  }

  // MARK: Names (design §5.4 item 4, §5.5)

  /// Checks every name of every rule, instantiated or not: it is a parameter of its rule, a rule, or a socket, which
  /// may stay undefined (RFC 8610 §3.9), and it takes as many generic arguments as that has parameters (§3.10). Also
  /// fills ``mentionsParameter`` and ``parameterIndex``.
  mutating func checkNames() throws(CDDLSchemaError) {
    mentionsParameter = [Bool](repeating: false, count: ast.nodes.count)
    parameterIndex = [Int32](repeating: -1, count: ast.nodes.count)
    for rule in ast.rules {
      // The first of two parameters with one name is the one it names.
      let parameters = Dictionary(ast.children(rule).dropLast().map(parameterName).enumerated().map { ($1, Int32($0)) }) { first, _ in first }
      // Each node once on the way down, and, in a generic rule, once more on the way up.
      var stack = [(node: ast.children(rule).last!, up: false)]
      while let (node, up) = stack.popLast() {
        let children = ast.children(node)
        if up {
          mentionsParameter[Int(node)] = parameterIndex[Int(node)] >= 0 || children.contains { mentionsParameter[Int($0)] }
          continue
        }
        if case .name(let id) = ast.nodes[Int(node)].kind {
          let name = ast.names[Int(id)]
          parameterIndex[Int(node)] = parameters[name] ?? -1
          try checkName(name, arguments: children.count, isParameter: parameterIndex[Int(node)] >= 0, at: node)
        }
        if !parameters.isEmpty { stack.append((node, true)) }
        for child in children { stack.append((child, false)) }
      }
    }
  }

  private func checkName(_ name: String, arguments: Int, isParameter: Bool, at node: Int32) throws(CDDLSchemaError) {
    let expected: Int
    if isParameter {
      expected = 0
    } else if let index = ruleIndex[name] {
      expected = rules[Int(index)].parameters.count
    } else if name.hasPrefix("$") {
      expected = 0
    } else {
      throw diagnostic(.undefinedName, "No rule defines \(name), and only a socket ($ or $$) may stay undefined (RFC 8610 §3.9)", at: node)
    }
    guard arguments != expected else { return }
    let message =
      switch (expected, arguments) {
      case (0, _): "\(name) takes no generic arguments (RFC 8610 §3.10)"
      case (1, 0): "\(name) is generic and needs 1 argument (RFC 8610 §3.10)"
      case (_, 0): "\(name) is generic and needs \(expected) arguments (RFC 8610 §3.10)"
      case (1, _): "\(name) takes 1 generic argument, not \(arguments) (RFC 8610 §3.10)"
      default: "\(name) takes \(expected) generic arguments, not \(arguments) (RFC 8610 §3.10)"
      }
    throw diagnostic(.genericArguments, message, at: node)
  }

  // MARK: Helpers

  func parameterName(_ node: Int32) -> String {
    guard case .parameter(let name) = ast.nodes[Int(node)].kind else { preconditionFailure("Not a parameter") }
    return ast.names[Int(name)]
  }

  /// The right side of a rule node.
  func body(of rule: Int32) -> Int32 { ast.children(rule).last! }

  /// Whether a rule node defines a group: `=` with a group on the right (design §5.2), or `//=`.
  func isGroupRule(_ rule: Int32) -> Bool {
    guard case .rule(_, _, let isGroup) = ast.nodes[Int(rule)].kind else { preconditionFailure("Not a rule") }
    return isGroup
  }

  /// `node` without the parentheses around it.
  func strip(_ node: Int32) -> Int32 {
    var node = node
    while ast.nodes[Int(node)].kind == .parenthesized { node = ast.children(node).first! }
    return node
  }

  /// Where a rule node's name is.
  func nameSpan(ofRule node: Int32) -> CDDLSpan {
    guard case .rule(let name, _, _) = ast.nodes[Int(node)].kind else { preconditionFailure("Not a rule") }
    let start = ast.nodes[Int(node)].offsets.lowerBound
    return ast.span(source: ast.nodes[Int(node)].source, offsets: start..<start + Int32(ast.names[Int(name)].utf8.count))
  }

  func diagnostic(_ code: CDDLDiagnostic.Code, _ message: String, at node: Int32) -> CDDLSchemaError {
    diagnostic(code, message, span: ast.span(of: isPrelude(node) ? blame : node))
  }

  func isPrelude(_ node: Int32) -> Bool { ast.nodes[Int(node)].source >= preludeSource }

  func diagnostic(_ code: CDDLDiagnostic.Code, _ message: String, span: CDDLSpan) -> CDDLSchemaError {
    CDDLSchemaError(diagnostics: [CDDLDiagnostic(code: code, message: message, span: span)])
  }
}

extension AST {
  /// Appends `other`'s sources, nodes and rules after this tree's, as if both had been parsed together: how the
  /// prelude follows a specification (RFC 8610 Appendix D). Names and strings are not merged, so compare them as
  /// text.
  mutating func append(_ other: AST) {
    let nodeBase = Int32(nodes.count)
    let listBase = Int32(lists.count)
    let nameBase = Int32(names.count)
    let stringBase = Int32(strings.count)
    let sourceBase = Int32(sources.count)
    for var node in other.nodes {
      switch node.kind {
      case .rule(let name, let assignment, let isGroup): node.kind = .rule(name: name + nameBase, assignment: assignment, isGroup: isGroup)
      case .parameter(let name): node.kind = .parameter(name: name + nameBase)
      case .control(let name): node.kind = .control(name: name + nameBase)
      case .name(let name): node.kind = .name(name + nameBase)
      case .bareword(let name): node.kind = .bareword(name + nameBase)
      case .text(let string): node.kind = .text(string + stringBase)
      case .bytes(let string): node.kind = .bytes(string + stringBase)
      default: break
      }
      node.children = node.children.lowerBound + listBase..<node.children.upperBound + listBase
      node.source += sourceBase
      nodes.append(node)
    }
    lists += other.lists.map { $0 + nodeBase }
    rules += other.rules.map { $0 + nodeBase }
    names += other.names
    strings += other.strings
    sources += other.sources
  }
}

extension Program {
  /// The program of the specification `ast` with the prelude after it (design §5.4–§5.8): rules and plugs, names,
  /// kinds, generic instances and lowering, each rule instance once, then the static checks. At most `maxNodes` IR
  /// nodes, list slots and instances are allocated, each counted before it is.
  init(compiling ast: AST, maxNodes: Int32) throws(CDDLSchemaError) {
    guard !ast.rules.isEmpty else {
      throw CDDLSchemaError(diagnostics: [CDDLDiagnostic(code: .noRules, message: "No source defines a rule (RFC 9682 §3.1)", span: nil)])
    }
    var compiler = Compiler(ast, nodeLimit: maxNodes)
    try compiler.collectRules()
    try compiler.checkNames()
    try compiler.lowerRules()
    self = compiler.program
    try check()
  }
}
