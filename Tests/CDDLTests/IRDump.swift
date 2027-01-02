@testable import CDDL

// Test-only helpers for the semantics tests: reading one text, and a compact rendering of the IR (recursive, which
// only tests may be).

/// The program of `text`, read as one source named "t".
func readCDDL(_ text: String, maxNodes: Int = CDDLSchemaOptions.defaultMaxNodes) throws(CDDLSchemaError) -> Program {
  try CDDLSchema(text, name: "t", options: CDDLSchemaOptions(maxNodes: maxNodes)).storage.program
}

/// The one diagnostic reading `text` gives, or `nil` when it reads.
func schemaDiagnostic(_ text: String, maxNodes: Int = CDDLSchemaOptions.defaultMaxNodes) -> CDDLDiagnostic? {
  do throws(CDDLSchemaError) {
    _ = try readCDDL(text, maxNodes: maxNodes)
    return nil
  } catch {
    return error.diagnostics.first
  }
}

/// The compiler once it has read `text` as far as it can, and the error that stopped it, for the tests that count
/// what reading did.
func compiling(_ text: String, maxNodes: Int = CDDLSchemaOptions.defaultMaxNodes) throws(CDDLSchemaError) -> (Compiler, CDDLSchemaError?) {
  var compiler = Compiler(try AST(parsing: [CDDLSource(name: "t", text: text)]), nodeLimit: CDDLSchemaOptions(maxNodes: maxNodes).nodeLimit)
  do throws(CDDLSchemaError) {
    try compiler.collectRules()
    try compiler.checkNames()
    try compiler.lowerRules()
    return (compiler, nil)
  } catch {
    return (compiler, error)
  }
}

/// The type rule `rule` of `text` rendered by ``dump(_:type:)``, or "error: code" when the text does not read.
func dumpRule(_ text: String, _ rule: String) -> String {
  do throws(CDDLSchemaError) {
    let program = try readCDDL(text)
    guard let id = program.typeRules[rule] else { return "no type rule \(rule)" }
    return dump(program, type: id)
  } catch {
    return "error: \(error.diagnostics[0].code)"
  }
}

/// A rendering of type `id` in the terms of the IR: `.ref`s are followed, except that another type rule's
/// placeholder shows as its name and a ref met again on the way shows as "…". Value sets show as `#0` for
/// `.majors(1)`, `#0.24` for `.head`, `1..3` and `{1, 5}` for integer sets, `binary16` for a float width, `#7.20`
/// for one simple value; `(a / b)` is a type choice, `(a // b)` a group choice, `(a, b)` a sequence, `n*m x` a
/// repetition or an entry's occurrence (none for 1*1), `k => v` and `k ^=> v` keys, `(t .op c)` a control.
func dump(_ program: Program, type id: TypeID) -> String {
  var dumper = IRDumper(program: program)
  return dumper.type(id, top: true)
}

/// As ``dump(_:type:)``, for a group.
func dump(_ program: Program, group id: GroupID) -> String {
  var dumper = IRDumper(program: program)
  return dumper.group(id)
}

private struct IRDumper {
  let program: Program
  let names: [TypeID: String]
  var path: Set<Int64> = []

  init(program: Program) {
    self.program = program
    names = Dictionary(program.typeRules.map { ($1, $0) }, uniquingKeysWith: min)
  }

  mutating func type(_ id: TypeID, top: Bool = false) -> String {
    switch program.types[Int(id)] {
    case .ref(let body):
      if !top, let name = names[id] { return name }
      guard path.insert(Int64(id)).inserted else { return "…" }
      defer { path.remove(Int64(id)) }
      return type(body)
    case .any: return "any"
    case .never: return "never"
    case .majors(let majors): return (0..<8).filter { majors & 1 << $0 != 0 }.map { "#\($0)" }.joined(separator: "|")
    case .head(let major, let ai): return "#\(major).\(ai)"
    case .integers(let set):
      let ranges = set.ranges.map { $0.lowerBound == $0.upperBound ? text($0.lowerBound) : "\(text($0.lowerBound))..\(text($0.upperBound))" }
      return ranges.count == 1 ? ranges[0] : "{\(ranges.joined(separator: ", "))}"
    case .floats(let set):
      var parts = set.width.map { ["binary\($0.rawValue)"] } ?? []
      parts += set.ranges.map { $0.lowerBound == $0.upperBound ? "\($0.lowerBound)" : "\($0.lowerBound)..\($0.upperBound)" }
      return parts.count == 1 ? parts[0] : "{\(parts.joined(separator: ", "))}"
    case .text(let string): return "\"\(String(decoding: program.strings[Int(string)], as: UTF8.self))\""
    case .bytes(let string): return "h'\(program.strings[Int(string)].map { String($0 >> 4, radix: 16) + String($0 & 15, radix: 16) }.joined())'"
    case .simple(let set):
      let values = (0...255).filter { set.contains(UInt8($0)) }
      return values.count == 1 ? "#7.\(values[0])" : "simple{\(values.first!)..\(values.last!)}"
    case .simpleHead(let number): return "#7.<\(type(number))>"
    case .tag(let numbers, let content):
      let head: String
      switch numbers {
      case .any: head = "#6"
      case .value(let value): head = "#6.\(value)"
      case .type(let number): head = "#6.<\(type(number))>"
      }
      return head + (content.map { "(\(type($0)))" } ?? "")
    case .choice(let range): return "(" + program.list(range).map { type($0) }.joined(separator: " / ") + ")"
    case .array(let group): return "[\(self.group(group))]"
    case .map(let group): return "{\(self.group(group))}"
    case .control(let index):
      let control = program.controls[Int(index)]
      return "(\(type(control.target)) .\(control.op.rawValue) \(type(control.controller)))"
    }
  }

  mutating func group(_ id: GroupID) -> String {
    switch program.groups[Int(id)] {
    case .ref(let body):
      guard path.insert(-1 - Int64(id)).inserted else { return "…" }
      defer { path.remove(-1 - Int64(id)) }
      return group(body)
    case .entry(let key, let cut, let value, let min, let max):
      let occurrence = min == 1 && max == 1 ? "" : "\(min)*\(max == -1 ? "" : "\(max)") "
      return occurrence + (key.map { type($0) + (cut ? " ^=> " : " => ") } ?? "") + type(value)
    case .sequence(let range): return "(" + program.list(range).map { group($0) }.joined(separator: ", ") + ")"
    case .choice(let range): return "(" + program.list(range).map { group($0) }.joined(separator: " // ") + ")"
    case .repetition(let min, let max, let body): return "\(min)*\(max == -1 ? "" : "\(max)") \(group(body))"
    case .never: return "never"
    }
  }

  private func text(_ value: Int65) -> String {
    guard value.negative else { return "\(value.argument)" }
    return value.argument == .max ? "-18446744073709551616" : "-\(value.argument + 1)"
  }
}
