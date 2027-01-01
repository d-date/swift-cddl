@testable import CDDL

// Test-only helpers for the syntax tests: parsing one text, and a compact rendering of the tree (recursive, which
// only tests may be).

/// `text` parsed as one source named "t".
func parseCDDL(_ text: String) throws(CDDLSchemaError) -> AST {
  try AST(parsing: [CDDLSource(name: "t", text: text)])
}

/// The one diagnostic reading `text` gives, or `nil` when it parses.
func syntaxDiagnostic(_ text: String) -> CDDLDiagnostic? {
  do throws(CDDLSchemaError) {
    _ = try parseCDDL(text)
    return nil
  } catch {
    return error.diagnostics.first
  }
}

/// The rules of `text` rendered by ``dump(_:_:)``, one per line, or the diagnostic's message.
func dumpCDDL(_ text: String) -> String {
  do throws(CDDLSchemaError) {
    let ast = try parseCDDL(text)
    return ast.rules.map { dump(ast, $0) }.joined(separator: "\n")
  } catch {
    return "error: \(error.diagnostics[0].message)"
  }
}

/// A fully bracketed rendering of `node`: `type a = T` and `group g = E` for rules, `(a / b)` for a type choice,
/// `(a .. b)`, `(a .size b)`, `paren(a)`, `n*m` for every occurrence (`?` is `0*1`), `h'…'` for every byte string.
func dump(_ ast: AST, _ node: Int32) -> String {
  let children = Array(ast.children(node))
  let list = { (separator: String) in children.map { dump(ast, $0) }.joined(separator: separator) }
  switch ast.nodes[Int(node)].kind {
  case .rule(let name, let assignment, let isGroup):
    let parameters = children.dropLast().map { dump(ast, $0) }
    let head = ast.names[Int(name)] + (parameters.isEmpty ? "" : "<\(parameters.joined(separator: ", "))>")
    let symbol = assignment == .equals ? "=" : assignment == .slashEquals ? "/=" : "//="
    return "\(isGroup ? "group" : "type") \(head) \(symbol) \(dump(ast, children.last!))"
  case .parameter(let name), .bareword(let name):
    return ast.names[Int(name)]
  case .typeChoice:
    return "(\(list(" / ")))"
  case .range(let inclusive):
    return "(\(dump(ast, children[0])) \(inclusive ? ".." : "...") \(dump(ast, children[1])))"
  case .control(let name):
    return "(\(dump(ast, children[0])) .\(ast.names[Int(name)]) \(dump(ast, children[1])))"
  case .integer(.unsigned(let value)):
    return "\(value)"
  case .integer(.negative(let n)):
    return n == .max ? "-18446744073709551616" : "-\(n + 1)"
  case .integer(.outOfRange):
    return "outOfRange"
  case .float(let bits):
    return "\(Double(bitPattern: bits))"
  case .text(let string):
    return "\"" + ast.strings[Int(string)].map(escaped).joined() + "\""
  case .bytes(let string):
    return "h'" + ast.strings[Int(string)].map { hex($0) }.joined() + "'"
  case .name(let name):
    return ast.names[Int(name)] + (children.isEmpty ? "" : "<\(list(", "))>")
  case .parenthesized:
    return "paren(\(list("")))"
  case .map:
    return "{\(list(""))}"
  case .array:
    return "[\(list(""))]"
  case .unwrap:
    return "~\(list(""))"
  case .enumeration:
    let child = children[0]
    return ast.nodes[Int(child)].kind == .group ? "&(\(dump(ast, child)))" : "&\(dump(ast, child))"
  case .tag(let number):
    return "#6\(head(number, ast, children))(\(dump(ast, children.last!)))"
  case .major(let major, let number):
    return "#\(major)\(head(number, ast, children))"
  case .any:
    return "#"
  case .group:
    return list(" // ")
  case .sequence:
    return list(", ")
  case .entry(let occurrence, let key):
    var text = occurrence.map { "\($0.min)*\($0.max.map(String.init) ?? "") " } ?? ""
    switch key {
    case .none: break
    case .arrow: text += "\(dump(ast, children[0])) => "
    case .cutArrow: text += "\(dump(ast, children[0])) ^=> "
    case .colon: text += "\(dump(ast, children[0])): "
    }
    let value = children.last!
    return text + (ast.nodes[Int(value)].kind == .group ? "(\(dump(ast, value)))" : dump(ast, value))
  }
}

private func head(_ number: HeadNumber, _ ast: AST, _ children: [Int32]) -> String {
  switch number {
  case .none: ""
  case .value(let value): ".\(value)"
  case .type: ".<\(dump(ast, children[0]))>"
  }
}

private func escaped(_ byte: UInt8) -> String {
  (0x20..<0x7F).contains(byte) && byte != UInt8(ascii: "\\") && byte != UInt8(ascii: "\"")
    ? String(UnicodeScalar(byte)) : "\\x\(hex(byte))"
}

private func hex(_ byte: UInt8) -> String {
  let digits = String(byte, radix: 16)
  return digits.count == 1 ? "0" + digits : digits
}
