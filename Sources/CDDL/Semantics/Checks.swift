// The static checks of design §5.8, on the lowered program: linear, and iterative.

extension Program {
  /// Rejects what the matcher could not stop on or cannot evaluate, then marks the maps whose members need key order:
  /// type left recursion, group left recursion, `.size` on a uint with a controller that is no integer constant
  /// (design §6.9), and ``keyOrderNeeded`` (§6.4.3). Left recursion comes first, so the later passes meet no cycle of
  /// `.ref`s.
  mutating func check() throws(CDDLSchemaError) {
    let sameItem = Digraph(count: types.count) { type, edges in
      switch types[Int(type)] {
      case .choice(let range): edges += list(range)
      case .ref(let body): edges.append(body)
      case .control(let index):
        let control = controls[Int(index)]
        edges.append(control.target)
        // These match the controller against the target item itself; a folded constant is a leaf.
        switch control.op {
        case .and, .within, .eq, .ne, .default: edges.append(control.controller)
        default: break
        }
      default: break
      }
    }
    if let cycle = sameItem.firstCycle() { throw leftRecursion(cycle, typeOrigins) }

    let structure = Digraph(count: groups.count) { group, edges in
      switch groups[Int(group)] {
      case .sequence(let range), .choice(let range): edges += list(range)
      case .repetition(_, _, let body), .ref(let body): edges.append(body)
      case .entry, .never: break
      }
    }
    let parents = structure.reversed()
    let nullable = nullableGroups(parents)
    // A sequence reaches child i while children 0..<i can match nothing (§5.8 item 3).
    let leftReach = Digraph(count: groups.count) { group, edges in
      switch groups[Int(group)] {
      case .sequence(let range):
        for child in list(range) {
          edges.append(child)
          if !nullable[Int(child)] { break }
        }
      case .choice(let range): edges += list(range)
      case .repetition(_, _, let body), .ref(let body): edges.append(body)
      case .entry, .never: break
      }
    }
    if let cycle = leftReach.firstCycle() { throw leftRecursion(cycle, groupOrigins) }

    let ends = refEnds()
    try checkSizeControllers(ends)
    markKeyOrder(parents, ends)
  }

  /// Per type node: the node its `.ref`s lead to, each `.ref` followed once. There is no cycle of them to follow
  /// once the check for left recursion has passed.
  private func refEnds() -> [TypeID] {
    var ends = [TypeID](repeating: -1, count: types.count)
    var path: [TypeID] = []
    for start in types.indices where ends[start] < 0 {
      var current = TypeID(start)
      while ends[Int(current)] < 0, case .ref(let body) = types[Int(current)] {
        path.append(current)
        current = body
      }
      let end = ends[Int(current)] < 0 ? current : ends[Int(current)]
      ends[Int(current)] = end
      for type in path { ends[Int(type)] = end }
      path.removeAll(keepingCapacity: true)
    }
    return ends
  }

  /// `uint .size N` needs N to be constant (design §6.9): a controller that is no integer set fails a target that may
  /// be a uint.
  private func checkSizeControllers(_ ends: [TypeID]) throws(CDDLSchemaError) {
    var unsigned: [Bool]?
    for (type, node) in types.enumerated() {
      guard case .control(let index) = node, controls[Int(index)].op == .size else { continue }
      let control = controls[Int(index)]
      if case .integers = types[Int(ends[Int(control.controller)])] { continue }
      if unsigned == nil { unsigned = mayMatchUnsigned() }
      guard unsigned![Int(control.target)] else { continue }
      throw CDDLSchemaError(diagnostics: [
        CDDLDiagnostic(
          code: .unsupported,
          message: ".size on an unsigned integer needs an integer constant as its controller (RFC 8610 §3.8.1, design §6.9)",
          span: span(typeOrigins[type])
        )
      ])
    }
  }

  /// Per type node: whether some uint may match it, through choices, `.ref`s and the targets of controls. One pass
  /// for every `.size`, rather than a walk for each.
  private func mayMatchUnsigned() -> [Bool] {
    let parents = Digraph(count: types.count) { type, edges in
      switch types[Int(type)] {
      case .choice(let range): edges += list(range)
      case .ref(let body): edges.append(body)
      case .control(let index): edges.append(controls[Int(index)].target)
      default: break
      }
    }.reversed()
    var unsigned = [Bool](repeating: false, count: types.count)
    var queue: [TypeID] = []
    for (type, node) in types.enumerated() {
      switch node {
      case .any, .head(major: 0, _): break
      case .majors(let majors) where majors & 1 != 0: break
      case .integers(let set) where set.ranges.contains(where: { !$0.upperBound.negative }): break
      default: continue
      }
      unsigned[type] = true
      queue.append(TypeID(type))
    }
    while let type = queue.popLast() {
      for parent in parents.successors(type) where !unsigned[Int(parent)] {
        unsigned[Int(parent)] = true
        queue.append(parent)
      }
    }
    return unsigned
  }

  /// §5.8 item 1, to a fixpoint: an entry with `min == 0`, a sequence of nullable groups, a choice with a nullable
  /// alternative, a repetition with `min == 0` or a nullable body, and a ref to a nullable group.
  private func nullableGroups(_ parents: Digraph) -> [Bool] {
    var nullable = [Bool](repeating: false, count: groups.count)
    // Per sequence: how many of its children are not known to be nullable yet.
    var waiting = [Int32](repeating: 0, count: groups.count)
    var queue: [Int32] = []
    for (group, node) in groups.enumerated() {
      switch node {
      case .entry(_, _, _, 0, _), .repetition(0, _, _): queue.append(Int32(group))
      case .sequence(let range):
        waiting[group] = Int32(range.count)
        if range.isEmpty { queue.append(Int32(group)) }
      default: break
      }
    }
    for group in queue { nullable[Int(group)] = true }
    while let group = queue.popLast() {
      for parent in parents.successors(group) where !nullable[Int(parent)] {
        if case .sequence = groups[Int(parent)] {
          waiting[Int(parent)] -= 1
          guard waiting[Int(parent)] == 0 else { continue }
        }
        nullable[Int(parent)] = true
        queue.append(parent)
      }
    }
    return nullable
  }

  /// §6.4.3: a map needs key order when its group reaches, without entering another map, an entry whose key type is
  /// not one value and whose upper bound is finite.
  private mutating func markKeyOrder(_ parents: Digraph, _ ends: [TypeID]) {
    var reaches = [Bool](repeating: false, count: groups.count)
    var queue: [Int32] = []
    for (group, node) in groups.enumerated() {
      guard case .entry(let key?, _, _, _, let max) = node, max != -1, literal(ends[Int(key)]) == nil else { continue }
      reaches[group] = true
      queue.append(Int32(group))
    }
    while let group = queue.popLast() {
      for parent in parents.successors(group) where !reaches[Int(parent)] {
        reaches[Int(parent)] = true
        queue.append(parent)
      }
    }
    for node in types {
      if case .map(let group) = node, reaches[Int(group)] { keyOrderNeeded[Int(group)] = true }
    }
  }

  /// The diagnostic for a cycle of nodes with these origins: at the first of them, the placeholder of the rule met
  /// first.
  private func leftRecursion(_ cycle: [Int32], _ origins: [Origin]) -> CDDLSchemaError {
    let first = cycle.filter { origins[Int($0)].span >= 0 }.min() ?? cycle.min()!
    let origin = origins[Int(first)]
    return CDDLSchemaError(diagnostics: [
      CDDLDiagnostic(
        code: .leftRecursion,
        message: "\(ruleNames[Int(origin.rule)]) reaches itself without consuming a data item or a member (RFC 8610 Appendix A, design §5.8)",
        span: span(origin)
      )
    ])
  }

  private func span(_ origin: Origin) -> CDDLSpan? {
    origin.span >= 0 ? spanTable[Int(origin.span)] : nil
  }
}

/// A directed graph over the IDs `0..<count`, in compressed rows.
struct Digraph {
  /// The edges of node v are `targets[starts[v]..<starts[v + 1]]`.
  private var starts: [Int32] = [0]
  private var targets: [Int32] = []

  /// The graph where `edges(v, &targets)` appends the successors of each node v.
  init(count: Int, edges: (Int32, inout [Int32]) -> Void) {
    starts.reserveCapacity(count + 1)
    for node in 0..<count {
      edges(Int32(node), &targets)
      starts.append(Int32(targets.count))
    }
  }

  private init(starts: [Int32], targets: [Int32]) {
    self.starts = starts
    self.targets = targets
  }

  func successors(_ node: Int32) -> ArraySlice<Int32> {
    targets[Int(starts[Int(node)])..<Int(starts[Int(node) + 1])]
  }

  /// The same nodes with every edge turned around.
  func reversed() -> Digraph {
    let count = starts.count - 1
    var starts = [Int32](repeating: 0, count: count + 1)
    for target in targets { starts[Int(target) + 1] += 1 }
    for node in 0..<count { starts[node + 1] += starts[node] }
    var next = starts
    var sources = [Int32](repeating: 0, count: targets.count)
    for node in 0..<count {
      for target in successors(Int32(node)) {
        sources[Int(next[Int(target)])] = Int32(node)
        next[Int(target)] += 1
      }
    }
    return Digraph(starts: starts, targets: sources)
  }

  /// The nodes of the first strongly connected component found that holds a cycle: more than one node, or one with an
  /// edge to itself.
  func firstCycle() -> [Int32]? {
    let (members, starts) = components()
    for index in starts.indices.dropLast() {
      let component = Array(members[starts[index]..<starts[index + 1]])
      if component.count > 1 || successors(component[0]).contains(component[0]) { return component }
    }
    return nil
  }

  /// The strongly connected components, each after those it reaches: component i is
  /// `members[starts[i]..<starts[i + 1]]`. Tarjan's algorithm, with an explicit stack of calls.
  func components() -> (members: [Int32], starts: [Int]) {
    let count = starts.count - 1
    var index = [Int32](repeating: -1, count: count)
    var low = [Int32](repeating: 0, count: count)
    var onStack = [Bool](repeating: false, count: count)
    var stack: [Int32] = []
    var members: [Int32] = []
    var componentStarts = [0]
    // The node of each call, and the next of its edges to follow.
    var calls: [(node: Int32, edge: Int32)] = []
    var next: Int32 = 0
    for root in 0..<Int32(count) where index[Int(root)] < 0 {
      func enter(_ node: Int32) {
        index[Int(node)] = next
        low[Int(node)] = next
        next += 1
        stack.append(node)
        onStack[Int(node)] = true
        calls.append((node, starts[Int(node)]))
      }
      enter(root)
      while let call = calls.last {
        let node = call.node
        if call.edge < starts[Int(node) + 1] {
          calls[calls.count - 1].edge += 1
          let target = targets[Int(call.edge)]
          if index[Int(target)] < 0 {
            enter(target)
          } else if onStack[Int(target)] {
            low[Int(node)] = min(low[Int(node)], index[Int(target)])
          }
          continue
        }
        calls.removeLast()
        if let parent = calls.last?.node { low[Int(parent)] = min(low[Int(parent)], low[Int(node)]) }
        guard low[Int(node)] == index[Int(node)] else { continue }
        repeat {
          let member = stack.removeLast()
          onStack[Int(member)] = false
          members.append(member)
        } while members.last != node
        componentStarts.append(members.count)
      }
    }
    return (members, componentStarts)
  }
}
