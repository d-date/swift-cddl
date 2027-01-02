// Generics, kinds, constants and lowering (design §5.4 item 3, §5.5, §5.6).
//
// Every rule instance is lowered once. A name becomes the one `.ref` placeholder of its instance, and the instance's
// right side joins a queue of jobs that fills the placeholder in its turn, so a rule's DAG is never expanded and no
// function here calls itself, directly or through another.

/// Whether a name stands for a type or a group (RFC 8610 Appendix C, `rule`).
enum RuleKind: Hashable {
  case type
  case group
}

/// A rule with its generic arguments, or one generic argument: "as if there were a rule of the form parameter =
/// argument" (RFC 8610 §3.10, design §5.5).
struct Instance {
  /// The rule instantiated; for an argument, the rule whose right side holds it.
  var rule: Int32
  /// A rule's arguments, as argument instances.
  var arguments: [Int32] = []
  /// An argument's node, or -1 for a rule.
  var node: Int32 = -1
  /// The rule instance an argument is read in, or -1 for a rule.
  var scope: Int32 = -1
  /// The node of the specification that first needed the instance: where a diagnostic at a node of the prelude
  /// points (``Compiler/blame``).
  var blame: Int32
  var kind: RuleKind?
  /// Where its aliases end, for `~`: see ``Compiler/terminal(of:)``.
  var terminal: Int32?
  /// The placeholders of design §5.6, -1 until first needed: the type, the group, what `~` gives (a group ID for an
  /// array or a map, a type ID for a tag) and what `&` gives.
  var typeRef: TypeID = -1
  var groupRef: GroupID = -1
  var unwrap: Int32 = -1
  var enumeration: TypeID = -1
  var constant: ConstantState = .unknown
}

/// What identifies an instance: a rule and its argument instances, or an argument node and its scope.
struct InstanceKey: Hashable {
  var rule: Int32
  var arguments: [Int32] = []
  var node: Int32 = -1
  var scope: Int32 = -1
}

enum ConstantState {
  case unknown
  /// Being evaluated: meeting it again means the rule reaches itself, so it is no constant.
  case evaluating
  case known(Constant?)
}

/// A constant's values (design §5.6). The IR folds a controller into one value-set node when one holds them.
enum Constant: Hashable {
  case integers(IntegerSet)
  case floats(FloatSet)
  case simple(SimpleSet)
  /// Index into ``AST/strings``, which ``Program/strings`` starts with.
  case text(Int32)
  case bytes(Int32)
  /// Values that no one value-set node holds: two different strings, or values of two kinds.
  case mixed

  /// The ranges of its set, which is what building it costs.
  var rangeCount: Int {
    switch self {
    case .integers(let set): set.ranges.count
    case .floats(let set): set.ranges.count
    default: 0
    }
  }

  /// One number: what the ordering controls compare with (RFC 8610 §3.8.6).
  var isNumber: Bool {
    switch self {
    case .integers(let set): set.single != nil
    case .floats(let set): set.single != nil
    default: false
    }
  }

  /// One value: what `.eq`, `.ne` and `.default` compare with (design §6.9).
  var isScalar: Bool {
    switch self {
    case .simple(let set): set.single != nil
    case .text, .bytes: true
    default: isNumber
    }
  }
}

/// A placeholder to fill: the right side of an instance as a type, as a group, unwrapped or enumerated.
enum Job {
  case type(Int32)
  case group(Int32)
  case unwrap(Int32)
  case enumeration(Int32)
}

/// What a name means where it is used.
enum Resolution {
  case instance(Int32)
  /// An undefined socket (RFC 8610 §3.9): an empty type choice, or an empty group choice for `$$`.
  case socket(isGroup: Bool)
}

/// Controls that a later release evaluates (design §3.1): reading them is `unsupported`, not `unknownControl`.
private let laterControls: Set<String> = [
  "regexp", "plus", "cat", "det", "abnf", "abnfb", "feature", "b64u", "b64u-sloppy", "b64c", "b64c-sloppy", "b32", "h32",
  "hex", "hexlc", "hexuc", "b45", "base10", "printf", "json", "join",
]

extension Compiler {
  // MARK: Rules

  /// Lowers every rule that takes no generic parameters, whether the root reaches it or not (design §5.5), then every
  /// instance they need, checks the generic rules that none of them instantiates, and fills the rule tables and the
  /// root (§5.4 item 5).
  mutating func lowerRules() throws(CDDLSchemaError) {
    canonical = [Int32](repeating: -1, count: rules.count)
    for (index, rule) in rules.enumerated() {
      guard rule.parameters.isEmpty else {
        program.genericRules.insert(rule.name)
        continue
      }
      let id = try instance(InstanceKey(rule: Int32(index)), at: rule.first)
      let kind = try kind(of: id)
      // A plug adds type choices or group choices, as the name is a type or a group (DT-26).
      for plug in rule.plugs where isGroupRule(plug) != (kind == .group) {
        let message = kind == .group ? "/= adds type choices, but \(rule.name) is a group" : "//= adds group choices, but \(rule.name) is a type"
        throw diagnostic(.kindMismatch, message + " (RFC 8610 §3.9)", span: nameSpan(ofRule: plug))
      }
      if kind == .group {
        _ = try groupRef(id, at: rule.first)
        program.groupRules.insert(rule.name)
      } else {
        program.typeRules[rule.name] = try typeRef(id, at: rule.first)
      }
    }
    // The first rule of the specification without generic parameters; none when it is a group (RFC 8610 §2.2.4).
    if let first = ast.rules.prefix(userRuleCount).first(where: { ast.children($0).count == 1 }),
      case .rule(let name, _, _) = ast.nodes[Int(first)].kind
    {
      let name = ast.names[Int(name)]
      program.root = program.groupRules.contains(name) ? nil : name
    }
    try runJobs()
    try checkUninstantiatedRules()
    try runJobs()
    try finishEnumerations()
    program.ruleNames = rules.map(\.name)
    program.spanTable = spans(of: spanNodes)
  }

  private mutating func runJobs() throws(CDDLSchemaError) {
    var next = 0
    while next < jobs.count {
      let job = jobs[next]
      next += 1
      switch job {
      case .type(let id):
        blame = instances[Int(id)].blame
        program.types[Int(instances[Int(id)].typeRef)] = .ref(try lowerBodies(of: id, .type))
      case .group(let id):
        blame = instances[Int(id)].blame
        program.groups[Int(instances[Int(id)].groupRef)] = .ref(try lowerBodies(of: id, .group))
      case .unwrap(let id):
        blame = instances[Int(id)].blame
        // `id` is where its aliases end, so its one right side is the container.
        let (node, scope) = singleBody(of: id)!
        let container = strip(node)
        let slot = Int(instances[Int(id)].unwrap)
        if case .tag = ast.nodes[Int(container)].kind {
          program.types[slot] = .ref(try lower(ast.children(container).last!, .type, scope: scope))
        } else {
          program.groups[slot] = .ref(try lower(ast.children(container).first!, .group, scope: scope))
        }
      case .enumeration(let id):
        blame = instances[Int(id)].blame
        var values: [Int32] = []
        if try kind(of: id) == .group {
          for (node, scope) in bodyNodes(of: id) { try walk(node, .entryValues, scope: scope, into: &values) }
        } else {
          // The group of an array or a map that `~` unwraps inside `&(…)`.
          let (node, scope) = singleBody(of: id)!
          try walk(ast.children(strip(node)).first!, .entryValues, scope: scope, into: &values)
        }
        entryValues[id] = values
      }
    }
    jobs.removeAll()
  }

  /// Fills the placeholders of `&` (RFC 8610 §2.2.2.2, DT-28) once every job has run: each is the choice of its
  /// entries' values and of what the groups it names add. Groups that name each other in a cycle, as a group that
  /// recurses on the right does (`g = (x: 1, ? g)`), share one choice of all their values: the least fixed point,
  /// where a `.ref` to the placeholder being filled would be a cycle that the check for left recursion rejects.
  private mutating func finishEnumerations() throws(CDDLSchemaError) {
    let names = Digraph(count: instances.count) { id, edges in
      for value in entryValues[id] ?? [] where value < 0 { edges.append(-1 - value) }
    }
    let (members, starts) = names.components()
    for index in starts.indices.dropLast() {
      let component = members[starts[index]..<starts[index + 1]].sorted()
      guard instances[Int(component[0])].enumeration >= 0 else { continue }
      let inside = Set(component)
      var alternatives: [Int32] = []
      for id in component {
        for value in entryValues[id]! {
          if value >= 0 {
            alternatives.append(value)
          } else if !inside.contains(-1 - value) {
            alternatives.append(instances[Int(-1 - value)].enumeration)
          }
        }
      }
      let first = instances[Int(component[0])]
      blame = first.blame
      let body = try choice(alternatives, instanceOrigin(component[0]), at: first.node >= 0 ? first.node : rules[Int(first.rule)].first)
      for id in component { program.types[Int(instances[Int(id)].enumeration)] = .ref(body) }
    }
  }

  /// An argument's right side, or a rule's `=` and plugs in file order as one choice (RFC 8610 Appendix C, item 2).
  private mutating func lowerBodies(of id: Int32, _ mode: Mode) throws(CDDLSchemaError) -> Int32 {
    let instance = instances[Int(id)]
    if instance.node >= 0 { return try lower(instance.node, mode, scope: instance.scope) }
    let rule = rules[Int(instance.rule)]
    var alternatives: [Int32] = []
    for node in (rule.definition.map { [$0] } ?? []) + rule.plugs {
      alternatives.append(try lower(body(of: node), mode, scope: id))
    }
    let origin = instanceOrigin(id)
    return mode == .group ? try groupChoice(alternatives, origin, at: rule.first) : try choice(alternatives, origin, at: rule.first)
  }

  /// Checks what no argument changes in the generic rules that no instance needs, as design §5.4 item 3 checks every
  /// position and Appendix B every rule (DT-16): each largest part of the right side that mentions no parameter is
  /// lowered, in an instance without arguments, as an instance would lower it; an argument that mentions none is an
  /// argument instance like any other; and a control on a parameter has its name checked, and its controller when
  /// that mentions none. What depends on a parameter waits for an instance.
  private mutating func checkUninstantiatedRules() throws(CDDLSchemaError) {
    for (index, rule) in rules.enumerated() where !rule.parameters.isEmpty && canonical[index] < 0 {
      let scope = try instance(InstanceKey(rule: Int32(index)), at: rule.first)
      let root = body(of: rule.definition!)
      guard mentionsParameter[Int(root)] else {
        _ = try kind(of: scope) == .group ? try groupRef(scope, at: root) : try typeRef(scope, at: root)
        continue
      }
      var stack = [(node: root, mode: isGroupRule(rule.definition!) ? Mode.group : .type)]
      while let (node, mode) = stack.popLast() {
        let children = ast.children(node)
        guard mentionsParameter[Int(node)] else {
          _ = try lower(node, mode, scope: scope)
          continue
        }
        switch ast.nodes[Int(node)].kind {
        case .name:
          for argument in children where !mentionsParameter[Int(argument)] {
            let id = try instance(InstanceKey(rule: Int32(index), node: argument, scope: scope), at: argument)
            _ = try kind(of: id) == .group ? try groupRef(id, at: argument) : try typeRef(id, at: argument)
          }
          stack += children.filter { mentionsParameter[Int($0)] }.map { ($0, .type) }
        case .control(let name):
          let op = try controlOperator(name, at: node)
          if !mentionsParameter[Int(children.last!)] { try checkController(op, try constant(children.last!, scope: scope), at: node) }
          stack += children.map { ($0, .type) }
        case .range:
          // A bound is a constant, never lowered as a type.
          for bound in children where !mentionsParameter[Int(bound)] {
            guard try constant(bound, scope: scope)?.isNumber == true else { throw rangeBounds(at: node) }
          }
        case .map, .array:
          stack += children.map { ($0, .group) }
        case .enumeration:
          stack += children.map { ($0, .enumeration) }
        case .entry where mode == .enumeration:
          stack.append((children.last!, .enumeration))
        case .entry:
          let value = children.last!
          stack += children.dropLast().map { ($0, .type) }
          stack.append((value, ast.nodes[Int(value)].kind == .group ? .group : .type))
        case .group, .sequence, .parenthesized:
          stack += children.map { ($0, mode) }
        default:
          stack += children.map { ($0, .type) }
        }
      }
    }
  }

  // MARK: Instances (design §5.5)

  /// What the name `node` means in the rule instance `scope`: a parameter of its rule first, which shadows rules and
  /// the prelude, then a rule with its arguments read in `scope`, then an undefined socket. ``checkNames()`` has
  /// rejected every other name.
  mutating func resolve(_ node: Int32, in scope: Int32) throws(CDDLSchemaError) -> Resolution {
    guard case .name(let id) = ast.nodes[Int(node)].kind else { preconditionFailure("Not a name") }
    let owner = instances[Int(scope)]
    if parameterIndex[Int(node)] >= 0 { return .instance(owner.arguments[Int(parameterIndex[Int(node)])]) }
    let name = ast.names[Int(id)]
    guard let rule = ruleIndex[name] else { return .socket(isGroup: name.hasPrefix("$$")) }
    var key = InstanceKey(rule: rule)
    for argument in ast.children(node) {
      // A parameter passed on, in parentheses or not (they only group, RFC 8610 §2.2.1), is the same argument, so
      // `tree<T> = [T, * tree<(T)>]` needs one instance.
      let parameter = parameterIndex[Int(strip(argument))]
      if parameter >= 0 {
        key.arguments.append(owner.arguments[Int(parameter)])
        continue
      }
      // An argument that mentions no parameter means the same in every instance of its rule.
      let argumentScope = mentionsParameter[Int(argument)] ? scope : canonical[Int(owner.rule)]
      key.arguments.append(try instance(InstanceKey(rule: owner.rule, node: argument, scope: argumentScope), at: argument))
    }
    return .instance(try instance(key, at: node))
  }

  /// The instance of `key`, made on first use. Each counts against ``CDDLSchemaOptions/maxNodes``, and so does each
  /// of its arguments, so generic rules that make new arguments at every stage (`a<T> = [a<[T]>]`) stop there.
  mutating func instance(_ key: InstanceKey, at node: Int32) throws(CDDLSchemaError) -> Int32 {
    if let id = instanceIDs[key] { return id }
    try charge(1 + key.arguments.count, at: node)
    let id = Int32(instances.count)
    let blame = isPrelude(node) ? blame : node
    instances.append(Instance(rule: key.rule, arguments: key.arguments, node: key.node, scope: key.scope, blame: blame))
    instanceIDs[key] = id
    if key.node < 0, canonical[Int(key.rule)] < 0 { canonical[Int(key.rule)] = id }
    return id
  }

  /// The one right side of `id` and the scope it is read in: an argument's, or the `=` of a type rule without plugs;
  /// `nil` otherwise.
  func singleBody(of id: Int32) -> (node: Int32, scope: Int32)? {
    let instance = instances[Int(id)]
    if instance.node >= 0 { return (instance.node, instance.scope) }
    let rule = rules[Int(instance.rule)]
    guard let definition = rule.definition, rule.plugs.isEmpty, !isGroupRule(definition) else { return nil }
    return (body(of: definition), id)
  }

  // MARK: Kinds (design §5.4 item 3)

  /// Whether `id` is a type or a group: a group rule or `//=` is a group, `/=` a type; `a = b` and `a = (b)` take the
  /// kind of `b`; any other right side is a type. A cycle of aliases is called a type here, and the check for left
  /// recursion rejects it (§5.8).
  mutating func kind(of id: Int32) throws(CDDLSchemaError) -> RuleKind {
    if let kind = instances[Int(id)].kind { return kind }
    var chain: [Int32] = []
    var seen: Set<Int32> = []
    var current = id
    var result = RuleKind.type
    chase: while seen.insert(current).inserted {
      if let kind = instances[Int(current)].kind {
        result = kind
        break
      }
      chain.append(current)
      aliasSteps += 1
      let instance = instances[Int(current)]
      let node: Int32
      let scope: Int32
      if instance.node >= 0 {
        (node, scope) = (instance.node, instance.scope)
      } else {
        let rule = rules[Int(instance.rule)]
        guard let definition = rule.definition else {
          result = isGroupRule(rule.plugs[0]) ? .group : .type
          break
        }
        guard !isGroupRule(definition) else {
          result = .group
          break
        }
        (node, scope) = (body(of: definition), current)
      }
      let alias = strip(node)
      guard case .name = ast.nodes[Int(alias)].kind else { break }
      switch try resolve(alias, in: scope) {
      case .instance(let next): current = next
      case .socket(let isGroup):
        result = isGroup ? .group : .type
        break chase
      }
    }
    for id in chain { instances[Int(id)].kind = result }
    return result
  }

  /// Where the aliases from `id` end, for `~` (design §5.6): the instance whose one right side is not a name; -1 when
  /// they end in a socket, a rule with plugs, a group rule or a cycle. Memoised on every instance of the chain, as
  /// ``kind(of:)`` is, so that each alias is followed once however many uses name it (§6.13 item 4).
  private mutating func terminal(of id: Int32) throws(CDDLSchemaError) -> Int32 {
    var chain: [Int32] = []
    var seen: Set<Int32> = []
    var current = id
    var result: Int32 = -1
    while seen.insert(current).inserted {
      if let terminal = instances[Int(current)].terminal {
        result = terminal
        break
      }
      chain.append(current)
      aliasSteps += 1
      guard let (node, scope) = singleBody(of: current) else { break }
      let stripped = strip(node)
      guard case .name = ast.nodes[Int(stripped)].kind else {
        result = current
        break
      }
      guard case .instance(let next) = try resolve(stripped, in: scope) else { break }
      current = next
    }
    for id in chain { instances[Int(id)].terminal = result }
    return result
  }

  /// What `~name` at `node` unwraps (RFC 8610 §3.7, DT-27): where the aliases of the name end, and whether that is an
  /// array or a map, whose group it gives, or a tag, whose content type it gives.
  private mutating func unwrapped(_ node: Int32, scope: Int32) throws(CDDLSchemaError) -> (instance: Int32, isGroup: Bool) {
    if case .instance(let id) = try resolve(ast.children(node).first!, in: scope) {
      let end = try terminal(of: id)
      switch end >= 0 ? ast.nodes[Int(strip(singleBody(of: end)!.node))].kind : nil {
      case .array?, .map?: return (end, true)
      case .tag?: return (end, false)
      default: break
      }
    }
    throw diagnostic(.kindMismatch, "~ unwraps only a name defined as a map, an array or a tag (RFC 8610 §3.7)", at: node)
  }

  // MARK: Placeholders (design §5.6)

  mutating func typeRef(_ id: Int32, at node: Int32) throws(CDDLSchemaError) -> TypeID {
    if instances[Int(id)].typeRef >= 0 { return instances[Int(id)].typeRef }
    let ref = try addType(.ref(-1), instanceOrigin(id), at: node)
    instances[Int(id)].typeRef = ref
    jobs.append(.type(id))
    return ref
  }

  private mutating func groupRef(_ id: Int32, at node: Int32) throws(CDDLSchemaError) -> GroupID {
    if instances[Int(id)].groupRef >= 0 { return instances[Int(id)].groupRef }
    let ref = try addGroup(.ref(-1), instanceOrigin(id), at: node)
    instances[Int(id)].groupRef = ref
    jobs.append(.group(id))
    return ref
  }

  private mutating func unwrapRef(_ id: Int32, isGroup: Bool, at node: Int32) throws(CDDLSchemaError) -> Int32 {
    if instances[Int(id)].unwrap >= 0 { return instances[Int(id)].unwrap }
    let origin = instanceOrigin(id)
    let ref = isGroup ? try addGroup(.ref(-1), origin, at: node) : try addType(.ref(-1), origin, at: node)
    instances[Int(id)].unwrap = ref
    jobs.append(.unwrap(id))
    return ref
  }

  private mutating func enumerationRef(_ id: Int32, at node: Int32) throws(CDDLSchemaError) -> TypeID {
    if instances[Int(id)].enumeration >= 0 { return instances[Int(id)].enumeration }
    let ref = try addType(.ref(-1), instanceOrigin(id), at: node)
    instances[Int(id)].enumeration = ref
    jobs.append(.enumeration(id))
    return ref
  }

  /// What the group `id` adds to a choice that `&` makes in `mode`: its placeholder, or `-1 - id` in
  /// ``Mode/entryValues``.
  private mutating func enumerated(_ id: Int32, _ mode: Mode, at node: Int32) throws(CDDLSchemaError) -> Int32 {
    let ref = try enumerationRef(id, at: node)
    return mode == .entryValues ? -1 - id : ref
  }

  // MARK: Constants (design §5.6)

  /// The values of `root`, read in `scope`, when it is a constant: literals, `#7.n` simple values, ranges,
  /// parentheses and choices of constants, through names of rules that do not reach themselves, each rule evaluated
  /// once (so `c_i = c_{i-1} / c_{i-1}` stays linear). `nil` when it is no constant.
  mutating func constant(_ root: Int32, scope: Int32) throws(CDDLSchemaError) -> Constant? {
    enum Step {
      case visit(Int32, scope: Int32)
      /// The union of the last `count` values, for the choice or the name at `node`.
      case union(Int, at: Int32)
      case range(Int32)
      case known(Int32)
    }
    var steps = [Step.visit(root, scope: scope)]
    var values: [Constant?] = []
    while let step = steps.popLast() {
      switch step {
      case .visit(let node, let scope):
        let children = ast.children(node)
        switch ast.nodes[Int(node)].kind {
        case .integer(let literal): values.append(.integers(IntegerSet(try integer(literal, at: node))))
        case .float(let bits): values.append(.floats(FloatSet(Double(bitPattern: bits))))
        case .text(let string): values.append(.text(string))
        case .bytes(let string): values.append(.bytes(string))
        case .major(7, .value(let number)):
          guard case .simple(let set) = try representation(7, number, at: node) else {
            values.append(nil)
            break
          }
          values.append(.simple(set))
        case .parenthesized:
          steps.append(.visit(children.first!, scope: scope))
        case .typeChoice, .range:
          steps.append(ast.nodes[Int(node)].kind == .typeChoice ? .union(children.count, at: node) : .range(node))
          for child in children.reversed() { steps.append(.visit(child, scope: scope)) }
        case .name:
          guard case .instance(let id) = try resolve(node, in: scope), try kind(of: id) == .type else {
            values.append(nil)
            break
          }
          switch instances[Int(id)].constant {
          case .known(let value): values.append(value)
          case .evaluating: values.append(nil)
          case .unknown:
            instances[Int(id)].constant = .evaluating
            steps.append(.known(id))
            let bodies = bodyNodes(of: id)
            if bodies.count > 1 { steps.append(.union(bodies.count, at: node)) }
            for (node, scope) in bodies.reversed() { steps.append(.visit(node, scope: scope)) }
          }
        default:
          values.append(nil)
        }
      case .union(let count, let node):
        // Each set is memoised, so rules that each add a value to the one before keep n sets of up to n values:
        // their ranges count against maxNodes before they are built (design §6.13 item 4).
        try charge(values.suffix(count).reduce(0) { $0 + ($1?.rangeCount ?? 0) }, at: node)
        let value = union(values.suffix(count))
        values.removeLast(count)
        values.append(value)
      case .range(let node):
        let upper = values.removeLast()
        let lower = values.removeLast()
        values.append(try range(lower, upper, at: node))
      case .known(let id):
        instances[Int(id)].constant = .known(values.last!)
      }
    }
    return values[0]
  }

  /// The right sides of an instance and their scopes: an argument's, or a rule's `=` and plugs in file order.
  private func bodyNodes(of id: Int32) -> [(Int32, Int32)] {
    let instance = instances[Int(id)]
    if instance.node >= 0 { return [(instance.node, instance.scope)] }
    let rule = rules[Int(instance.rule)]
    return ((rule.definition.map { [$0] } ?? []) + rule.plugs).map { (body(of: $0), id) }
  }

  /// `nil` when one of `values` is no constant.
  private func union(_ values: ArraySlice<Constant?>) -> Constant? {
    guard !values.contains(where: { $0 == nil }), let first = values.first, let first else { return nil }
    switch first {
    case .integers:
      var sets: [IntegerSet] = []
      for value in values {
        guard case .integers(let set)? = value else { return .mixed }
        sets.append(set)
      }
      return .integers(IntegerSet(unionOf: sets))
    case .floats:
      var sets: [FloatSet] = []
      for value in values {
        guard case .floats(let set)? = value else { return .mixed }
        sets.append(set)
      }
      return .floats(FloatSet(unionOf: sets))
    case .simple:
      var union = SimpleSet()
      for value in values {
        guard case .simple(let set)? = value else { return .mixed }
        union = union.union(set)
      }
      return .simple(union)
    case .text(let string), .bytes(let string):
      for value in values {
        switch (first, value) {
        case (.text, .text(let other)?), (.bytes, .bytes(let other)?):
          guard ast.strings[Int(other)] == ast.strings[Int(string)] else { return .mixed }
        default:
          return .mixed
        }
      }
      return first
    case .mixed:
      return .mixed
    }
  }

  /// `lower..upper` or `lower...upper` (RFC 8610 §2.2.2.1): both bounds one integer or both one float (DT-50).
  private func range(_ lower: Constant?, _ upper: Constant?, at node: Int32) throws(CDDLSchemaError) -> Constant {
    guard case .range(let inclusive) = ast.nodes[Int(node)].kind else { preconditionFailure("Not a range") }
    switch (lower, upper) {
    case (.integers(let a)?, .integers(let b)?):
      if let a = a.single, let b = b.single { return .integers(IntegerSet(a, b, exclusive: !inclusive)) }
    case (.floats(let a)?, .floats(let b)?):
      if let a = a.single, let b = b.single { return .floats(FloatSet(a, b, exclusive: !inclusive)) }
    default:
      break
    }
    throw rangeBounds(at: node)
  }

  private func rangeBounds(at node: Int32) -> CDDLSchemaError {
    diagnostic(.unsupported, "The bounds of a range must be two integer constants or two float constants (RFC 8610 §2.2.2.1)", at: node)
  }

  private func integer(_ literal: IntegerLiteral, at node: Int32) throws(CDDLSchemaError) -> Int65 {
    switch literal {
    case .unsigned(let value): return Int65(negative: false, argument: value)
    case .negative(let value): return Int65(negative: true, argument: value)
    case .outOfRange:
      throw diagnostic(.unsupported, "This version reads integer literals in -2^64...2^64-1 only (design §6.11.1)", at: node)
    }
  }

  private func representation(_ major: UInt8, _ number: UInt64?, at node: Int32) throws(CDDLSchemaError) -> TypeNode {
    guard let type = TypeNode.representation(major: major, number) else {
      throw diagnostic(.syntax, "No representation type: the major type is 0 to 7, and #0 to #5 take a number up to 31 (RFC 8610 §2.2.3, design §6.11.3)", at: node)
    }
    return type
  }

  // MARK: The walk

  /// How a walk reads a node.
  enum Mode {
    case type
    case group
    /// The value types of a group's entries, for `&` (RFC 8610 §2.2.2.2): keys and occurrences are dropped. A node in
    /// this mode leaves any number of results, which the `.collect` frame around it makes into one choice.
    case enumeration
    case collect
    /// As ``enumeration``, for the placeholder of an instance's `&`: a group it names leaves `-1 - instance` rather
    /// than that group's placeholder, for ``finishEnumerations()``.
    case entryValues
  }

  private struct Frame {
    var node: Int32
    var scope: Int32
    var mode: Mode
    var finishing = false
    /// Where the results of the children start.
    var base = 0
    /// A control's folded controller; for an entry, -2 when its value is a `(…)` group.
    var extra: Int32 = -1
  }

  /// Lowers `root`, read in the rule instance `scope`, with an explicit stack: a node's frame starts, leaves its
  /// children's frames above it, and finishes once they have left their results.
  mutating func lower(_ root: Int32, _ mode: Mode, scope: Int32) throws(CDDLSchemaError) -> Int32 {
    var results: [Int32] = []
    try walk(root, mode == .enumeration ? .collect : mode, scope: scope, into: &results)
    return results[0]
  }

  /// Appends what `root` in `mode` leaves to `results`: one ID, or any number in the enumeration modes.
  private mutating func walk(_ root: Int32, _ mode: Mode, scope: Int32, into results: inout [Int32]) throws(CDDLSchemaError) {
    var frames = [Frame(node: root, scope: scope, mode: mode)]
    while let frame = frames.popLast() {
      guard frame.finishing else {
        try start(frame, &frames, &results)
        continue
      }
      let id = try finish(frame, results[frame.base...])
      results.removeSubrange(frame.base...)
      results.append(id)
    }
  }

  /// Pushes `frame` to finish after `children`, read in `mode`.
  private func wait(_ frame: Frame, for children: some BidirectionalCollection<Int32>, _ mode: Mode, _ frames: inout [Frame], _ results: [Int32]) {
    var frame = frame
    frame.finishing = true
    frame.base = results.count
    frames.append(frame)
    for child in children.reversed() { frames.append(Frame(node: child, scope: frame.scope, mode: mode)) }
  }

  /// Pushes `nodes`, read in `mode`, in place of the frame that starts.
  private func expand(_ nodes: some BidirectionalCollection<Int32>, _ mode: Mode, scope: Int32, _ frames: inout [Frame]) {
    for node in nodes.reversed() { frames.append(Frame(node: node, scope: scope, mode: mode)) }
  }

  private mutating func start(_ frame: Frame, _ frames: inout [Frame], _ results: inout [Int32]) throws(CDDLSchemaError) {
    let node = frame.node
    let scope = frame.scope
    let children = ast.children(node)
    switch frame.mode {
    case .collect:
      wait(frame, for: [node], .enumeration, &frames, results)
    case .enumeration, .entryValues:
      switch ast.nodes[Int(node)].kind {
      case .group, .sequence, .parenthesized:
        expand(children, frame.mode, scope: scope, &frames)
      case .entry:
        expand([children.last!], frame.mode, scope: scope, &frames)
      case .name:
        switch try resolve(node, in: scope) {
        case .instance(let id): results.append(try kind(of: id) == .group ? try enumerated(id, frame.mode, at: node) : try typeRef(id, at: node))
        case .socket(isGroup: true): break
        case .socket(isGroup: false): results.append(try addType(.never, origin(node, scope), at: node))
        }
      case .unwrap:
        let (id, isGroup) = try unwrapped(node, scope: scope)
        results.append(isGroup ? try enumerated(id, frame.mode, at: node) : try unwrapRef(id, isGroup: false, at: node))
      default:
        frames.append(Frame(node: node, scope: scope, mode: .type))
      }
    case .group:
      switch ast.nodes[Int(node)].kind {
      case .group, .sequence:
        if children.count == 1 { expand(children, .group, scope: scope, &frames) } else { wait(frame, for: children, .group, &frames, results) }
      case .entry(let occurrence, let key):
        let value = children.last!
        if ast.nodes[Int(value)].kind == .group {
          var frame = frame
          frame.extra = -2
          wait(frame, for: [value], .group, &frames, results)
        } else if key == .none, let group = try groupValue(value, scope: scope) {
          results.append(try repeated(group, occurrence, origin(node, scope), at: node))
        } else {
          wait(frame, for: children, .type, &frames, results)
        }
      default:
        // The right side of a rule that names a group (`g = h`, `g = (h)`), which its kind says it is.
        guard let group = try groupValue(node, scope: scope) else { preconditionFailure("A group rule whose right side is a type") }
        results.append(group)
      }
    case .type:
      switch ast.nodes[Int(node)].kind {
      case .typeChoice, .tag, .major(_, .type):
        wait(frame, for: children, .type, &frames, results)
      case .map, .array:
        wait(frame, for: children, .group, &frames, results)
      case .control(let name):
        try startControl(frame, name: name, &frames, results)
      case .parenthesized:
        expand(children, .type, scope: scope, &frames)
      case .range:
        guard let constant = try constant(node, scope: scope) else { preconditionFailure("A range is a constant or an error") }
        results.append(try fold(constant, origin(node, scope), at: node))
      case .integer(let literal):
        results.append(try addType(.integers(IntegerSet(try integer(literal, at: node))), origin(node, scope), at: node))
      case .float(let bits):
        results.append(try addType(.floats(FloatSet(Double(bitPattern: bits))), origin(node, scope), at: node))
      case .text(let string):
        results.append(try addType(.text(string), origin(node, scope), at: node))
      case .bytes(let string):
        results.append(try addType(.bytes(string), origin(node, scope), at: node))
      case .bareword(let name):
        // `bareword:` is the text of the name (RFC 8610 §3.5.1).
        let string = barewords[name] ?? Int32(program.strings.count)
        if barewords[name] == nil {
          barewords[name] = string
          program.strings.append(Array(ast.names[Int(name)].utf8))
        }
        results.append(try addType(.text(string), origin(node, scope), at: node))
      case .name:
        switch try resolve(node, in: scope) {
        case .instance(let id):
          guard try kind(of: id) == .type else { throw groupForType(at: node) }
          results.append(try typeRef(id, at: node))
        case .socket(isGroup: false):
          results.append(try addType(.never, origin(node, scope), at: node))
        case .socket(isGroup: true):
          throw groupForType(at: node)
        }
      case .unwrap:
        let (id, isGroup) = try unwrapped(node, scope: scope)
        guard !isGroup else { throw groupForType(at: node) }
        results.append(try unwrapRef(id, isGroup: false, at: node))
      case .enumeration:
        let group = children.first!
        guard case .name = ast.nodes[Int(group)].kind else {
          frames.append(Frame(node: group, scope: scope, mode: .collect))
          break
        }
        switch try resolve(group, in: scope) {
        case .instance(let id):
          guard try kind(of: id) == .group else {
            throw diagnostic(.kindMismatch, "& turns a group into a choice, and this is a type (RFC 8610 §2.2.2.2)", at: group)
          }
          results.append(try enumerationRef(id, at: group))
        case .socket(isGroup: true):
          results.append(try addType(.never, origin(node, scope), at: node))
        case .socket(isGroup: false):
          throw diagnostic(.kindMismatch, "& turns a group into a choice, and this is a type (RFC 8610 §2.2.2.2)", at: group)
        }
      case .major(let major, let number):
        let value: UInt64? = if case .value(let value) = number { value } else { nil }
        results.append(try addType(try representation(major, value, at: node), origin(node, scope), at: node))
      case .any:
        results.append(try addType(.any, origin(node, scope), at: node))
      case .rule, .parameter, .group, .sequence, .entry:
        preconditionFailure("Not a type")
      }
    }
  }

  private mutating func finish(_ frame: Frame, _ results: ArraySlice<Int32>) throws(CDDLSchemaError) -> Int32 {
    let node = frame.node
    let origin = origin(node, frame.scope)
    if frame.mode == .collect { return try choice(results, origin, at: node) }
    switch ast.nodes[Int(node)].kind {
    case .typeChoice:
      return try choice(results, origin, at: node)
    case .map:
      return try addType(.map(results.first!), origin, at: node)
    case .array:
      return try addType(.array(results.first!), origin, at: node)
    case .tag(let number):
      let numbers: TagNumbers =
        switch number {
        case .none: .any
        case .value(let value): .value(value)
        case .type: .type(results.first!)
        }
      return try addType(.tag(numbers, content: results.last!), origin, at: node)
    case .major:
      return try addType(.simpleHead(results.first!), origin, at: node)
    case .control(let name):
      let controller = frame.extra >= 0 ? frame.extra : results.last!
      program.controls.append(Control(op: Control.Operator(rawValue: ast.names[Int(name)])!, target: results.first!, controller: controller))
      return try addType(.control(Int32(program.controls.count - 1)), origin, at: node)
    case .group:
      return try groupChoice(results, origin, at: node)
    case .sequence:
      try charge(results.count, at: node)
      return try addGroup(.sequence(program.addList(Array(results))), origin, at: node)
    case .entry(let occurrence, let key):
      if frame.extra == -2 { return try repeated(results.first!, occurrence, origin, at: node) }
      let entry = GroupNode.entry(
        key: key == .none ? nil : results.first!,
        cut: key == .cutArrow || key == .colon,
        value: results.last!,
        occurrence: Occurrence(occurrence)
      )
      return try addGroup(entry, origin, at: node)
    default:
      preconditionFailure("Nothing to finish")
    }
  }

  /// A control (RFC 8610 §3.8, design §6.9). A constant controller that one value-set node holds is folded into it
  /// (design §5.6).
  private mutating func startControl(_ frame: Frame, name: Int32, _ frames: inout [Frame], _ results: [Int32]) throws(CDDLSchemaError) {
    let node = frame.node
    let op = try controlOperator(name, at: node)
    let (target, controller) = (ast.children(node).first!, ast.children(node).last!)
    var frame = frame
    let constant = try constant(controller, scope: frame.scope)
    try checkController(op, constant, at: node)
    if let constant, constant != .mixed {
      frame.extra = try fold(constant, origin(controller, frame.scope), at: controller)
    }
    wait(frame, for: frame.extra >= 0 ? [target] : [target, controller], .type, &frames, results)
  }

  /// The operator that the control at `node` names.
  private func controlOperator(_ name: Int32, at node: Int32) throws(CDDLSchemaError) -> Control.Operator {
    let operatorName = ast.names[Int(name)]
    guard let op = Control.Operator(rawValue: operatorName) else {
      if laterControls.contains(operatorName) {
        throw diagnostic(.unsupported, ".\(operatorName) is not implemented in this version (design §3.1)", at: node)
      }
      throw diagnostic(.unknownControl, "No supported RFC defines the control .\(operatorName) (RFC 8610 §3.8)", at: node)
    }
    return op
  }

  /// The ordering controls need one number as their controller (RFC 8610 §3.8.6); `.eq`, `.ne` and `.default`
  /// compare with one scalar when the controller is a constant, and a constant of several values is `unsupported`
  /// (design §6.9, DT-36, DT-37).
  private func checkController(_ op: Control.Operator, _ constant: Constant?, at node: Int32) throws(CDDLSchemaError) {
    switch op {
    case .lt, .le, .gt, .ge:
      guard constant?.isNumber == true else {
        throw diagnostic(.invalidControl, ".\(op.rawValue) needs one number as its controller (RFC 8610 §3.8.6)", at: node)
      }
    case .eq, .ne, .default:
      guard constant?.isScalar != false else {
        throw diagnostic(.unsupported, ".\(op.rawValue) compares with one value, and this constant controller has several (design §6.9)", at: node)
      }
    default:
      break
    }
  }

  /// The group an entry's value stands for when it is not a type: a named group, an unwrapped array or map (RFC 8610
  /// §3.7), or an undefined `$$` socket (§3.9); `nil` for a type. `(…)` groups are the caller's.
  private mutating func groupValue(_ value: Int32, scope: Int32) throws(CDDLSchemaError) -> GroupID? {
    let node = strip(value)
    switch ast.nodes[Int(node)].kind {
    case .name:
      switch try resolve(node, in: scope) {
      case .instance(let id): return try kind(of: id) == .group ? try groupRef(id, at: node) : nil
      case .socket(let isGroup): return isGroup ? try addGroup(.never, origin(node, scope), at: node) : nil
      }
    case .unwrap:
      let (id, isGroup) = try unwrapped(node, scope: scope)
      return isGroup ? try unwrapRef(id, isGroup: true, at: node) : nil
    default:
      return nil
    }
  }

  private func groupForType(at node: Int32) -> CDDLSchemaError {
    diagnostic(.kindMismatch, "A group is here, where a type is needed (RFC 8610 Appendix C)", at: node)
  }

  // MARK: Nodes

  private mutating func fold(_ constant: Constant, _ origin: Origin, at node: Int32) throws(CDDLSchemaError) -> TypeID {
    let type: TypeNode =
      switch constant {
      case .integers(let set): .integers(set)
      case .floats(let set): .floats(set)
      case .simple(let set): .simple(set)
      case .text(let string): .text(string)
      case .bytes(let string): .bytes(string)
      case .mixed: preconditionFailure("No one value-set node holds it")
      }
    return try addType(type, origin, at: node)
  }

  /// `occurrence` on `group`, which stays itself without one.
  private mutating func repeated(_ group: GroupID, _ occurrence: OccurrenceIndicator?, _ origin: Origin, at node: Int32) throws(CDDLSchemaError) -> GroupID {
    guard occurrence != nil else { return group }
    return try addGroup(.repetition(Occurrence(occurrence), body: group), origin, at: node)
  }

  /// The type choice of `ids` in order, each once; the one alternative itself, or `.never` for none.
  private mutating func choice(_ ids: some Collection<Int32>, _ origin: Origin, at node: Int32) throws(CDDLSchemaError) -> TypeID {
    let unique = deduplicated(ids)
    switch unique.count {
    case 0: return try addType(.never, origin, at: node)
    case 1: return unique[0]
    default:
      try charge(unique.count, at: node)
      return try addType(.choice(program.addList(unique)), origin, at: node)
    }
  }

  /// The group choice of `ids`, as ``choice(_:_:at:)``.
  private mutating func groupChoice(_ ids: some Collection<Int32>, _ origin: Origin, at node: Int32) throws(CDDLSchemaError) -> GroupID {
    let unique = deduplicated(ids)
    switch unique.count {
    case 0: return try addGroup(.never, origin, at: node)
    case 1: return unique[0]
    default:
      try charge(unique.count, at: node)
      return try addGroup(.choice(program.addList(unique)), origin, at: node)
    }
  }

  private func deduplicated(_ ids: some Collection<Int32>) -> [Int32] {
    // ponytail: a linear scan for the few alternatives most choices have, a set beyond.
    guard ids.count > 8 else { return ids.reduce(into: []) { if !$0.contains($1) { $0.append($1) } } }
    var seen: Set<Int32> = []
    return ids.filter { seen.insert($0).inserted }
  }

  private mutating func addType(_ type: TypeNode, _ origin: Origin, at node: Int32) throws(CDDLSchemaError) -> TypeID {
    try charge(1, at: node)
    return program.addType(type, origin)
  }

  private mutating func addGroup(_ group: GroupNode, _ origin: Origin, at node: Int32) throws(CDDLSchemaError) -> GroupID {
    try charge(1, at: node)
    return program.addGroup(group, origin)
  }

  /// Counts `count` allocations against ``CDDLSchemaOptions/maxNodes`` before they happen.
  private mutating func charge(_ count: Int, at node: Int32) throws(CDDLSchemaError) {
    guard count <= Int(nodeLimit) - used else {
      throw diagnostic(.limitExceeded, "Reading this schema needs more than \(nodeLimit) IR nodes (CDDLSchemaOptions.maxNodes)", at: node)
    }
    used += count
  }

  // MARK: Origins

  /// Where an IR node made from `node`, in the rule instance `scope`, comes from.
  private mutating func origin(_ node: Int32, _ scope: Int32) -> Origin {
    Origin(span: spanIndex(node), rule: instances[Int(scope)].rule)
  }

  /// The origin of an instance's placeholders: its rule, or an argument's node.
  private mutating func instanceOrigin(_ id: Int32) -> Origin {
    let instance = instances[Int(id)]
    return Origin(span: spanIndex(instance.node >= 0 ? instance.node : rules[Int(instance.rule)].first), rule: instance.rule)
  }

  private mutating func spanIndex(_ node: Int32) -> Int32 {
    guard ast.nodes[Int(node)].source < preludeSource else { return -1 }
    if let index = spanIndices[node] { return index }
    let index = Int32(spanNodes.count)
    spanNodes.append(node)
    spanIndices[node] = index
    return index
  }

  /// The spans of `nodes`, in one pass over each source in offset order. ``AST/span(of:)`` counts a column from the
  /// start of its line, which for many nodes on one long line would be quadratic.
  private func spans(of nodes: [Int32]) -> [CDDLSpan] {
    let order = nodes.indices.sorted {
      let (a, b) = (ast.nodes[Int(nodes[$0])], ast.nodes[Int(nodes[$1])])
      return (a.source, a.offsets.lowerBound) < (b.source, b.offsets.lowerBound)
    }
    var spans = [CDDLSpan?](repeating: nil, count: nodes.count)
    var source: Int32 = -1
    var line = 0
    var offset = 0
    var column = 1
    for index in order {
      let node = ast.nodes[Int(nodes[index])]
      let text = ast.sources[Int(node.source)]
      if node.source != source {
        (source, line, offset, column) = (node.source, 0, 0, 1)
      }
      let start = Int(node.offsets.lowerBound)
      while line + 1 < text.lineStarts.count, Int(text.lineStarts[line + 1]) <= start {
        line += 1
        (offset, column) = (Int(text.lineStarts[line]), 1)
      }
      for byte in text.utf8[offset..<start] where byte & 0xC0 != 0x80 { column += 1 }
      offset = start
      spans[index] = CDDLSpan(source: text.name, utf8Offsets: start..<Int(node.offsets.upperBound), line: line + 1, column: column)
    }
    return spans.map { $0! }
  }
}

extension Occurrence {
  /// A parsed occurrence indicator, or 1*1 for none.
  init(_ indicator: OccurrenceIndicator?) {
    self = indicator.map { Occurrence(min: $0.min, max: $0.max) } ?? .bounds(min: 1, max: 1)
  }
}
