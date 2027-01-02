import CBOR

#if canImport(FoundationEssentials)
  import FoundationEssentials
#else
  import Foundation
#endif

// The invariants of design §10.5, for FuzzCDDL. Each broken invariant is a `preconditionFailure`.

/// Tighter than the defaults, so that one input stays far inside libFuzzer's timeout.
///
/// Reading a schema takes up to about 120,000 instructions per node in a debug build with ASan, the fuzz job's build, and each schema is read twice.
package let fuzzSchemaOptions = CDDLSchemaOptions(maxNodes: 10_000)
/// Tighter than the defaults, so that one input stays far inside libFuzzer's timeout.
///
/// A step takes up to about 75,000 instructions in a debug build with ASan, the fuzz job's build: the most is a literal key looked up in a map of up to 8 members, which compares it with each key in one step. Modes 1 and 2 validate one input up to five times, so with ``fuzzSchemaOptions`` one input costs up to about 6 G instructions.
package let fuzzValidationOptions = CDDLValidationOptions(maxSteps: 10_000, maxDecodedBytes: 1 << 20)

/// Reads `sources` twice, and traps unless both reads give the same diagnostics or the same root.
package func fuzzSchema(_ sources: [CDDLSource]) -> CDDLSchema? {
  let first = Result { () throws(CDDLSchemaError) in try CDDLSchema(sources: sources, options: fuzzSchemaOptions) }
  let second = Result { () throws(CDDLSchemaError) in try CDDLSchema(sources: sources, options: fuzzSchemaOptions) }
  switch (first, second) {
  case (.success(let schema), .success(let again)):
    guard schema.root == again.root else { preconditionFailure("Two reads of one schema found different roots") }
    return schema
  case (.failure(let error), .failure(let again)):
    guard error == again else { preconditionFailure("Two reads of one schema reported \(error) and \(again)") }
    return nil
  default:
    preconditionFailure("One read of a schema failed and the other did not")
  }
}

/// Validates the bytes twice, then the value they decode to as ``fuzzValidation(_:value:rule:)`` does.
package func fuzzValidation(_ schema: CDDLSchema, cbor bytes: UnsafeRawBufferPointer, rule: String?) {
  let first = Result { () throws(CDDLValidationError) in
    try schema.validate(cbor: bytes, rule: rule, options: fuzzValidationOptions)
  }
  let second = Result { () throws(CDDLValidationError) in
    try schema.validate(cbor: bytes, rule: rule, options: fuzzValidationOptions)
  }
  guard first == second else { preconditionFailure("Two validations of the same bytes gave \(first) and \(second)") }
  let decoding = CBORDecodingOptions(maxDepth: fuzzValidationOptions.maxDepth)
  guard let value = try? CBORValue(decoding: bytes, options: decoding) else { return }
  fuzzValidation(schema, value: value, rule: rule)
}

/// Validates `value` and traps unless two runs agree, reversing every map gives the same verdict (design §6.4.3), and twice the steps give the same result or the first run ran out of steps.
///
/// A first run that ends within its steps is run again with twice the steps, which checks both that the runs agree and that more steps change nothing. One that runs out of steps is run again with the same steps, since twice as many may give a verdict.
package func fuzzValidation(_ schema: CDDLSchema, value: CBORValue, rule: String?) {
  func validate(_ value: CBORValue, maxSteps: Int) -> Result<CDDLMatch, CDDLValidationError> {
    var options = fuzzValidationOptions
    options.maxSteps = maxSteps
    return Result { () throws(CDDLValidationError) in try schema.validate(value, rule: rule, options: options) }
  }
  let steps = fuzzValidationOptions.maxSteps
  let first = validate(value, maxSteps: steps)
  if first == .failure(.limitExceeded(.steps)) {
    let second = validate(value, maxSteps: steps)
    guard first == second else { preconditionFailure("Two validations of the same value gave \(first) and \(second)") }
  } else {
    let doubled = validate(value, maxSteps: 2 * steps)
    guard doubled == first else { preconditionFailure("A second validation, with twice the steps, turned \(first) into \(doubled)") }
  }

  let reversed = validate(reversingMaps(value), maxSteps: steps)
  if let verdict = Verdict(first), let reversedVerdict = Verdict(reversed), verdict != reversedVerdict {
    preconditionFailure("Reversing the maps of \(value) turned \(first) into \(reversed)")
  }
  // TODO(0.1): work <= C * steps + D and peak live structures <= C' * steps + D' (design §10.5), once the engine
  // counts its work apart from charging it.
}

/// What a validation decided, without the mismatch's path and span, which may depend on the order of map entries;
/// `nil` when a bound stopped it.
private enum Verdict: Equatable {
  case match(CDDLMatch)
  case mismatch
  case noVerdict(CDDLValidationError)

  init?(_ result: Result<CDDLMatch, CDDLValidationError>) {
    switch result {
    case .success(let match): self = .match(match)
    case .failure(.mismatch): self = .mismatch
    case .failure(.limitExceeded): return nil
    case .failure(let error): self = .noVerdict(error)
    }
  }
}

/// `value` with the entries of every map in reverse order, keys left as they are. Built with an explicit stack,
/// so the depth of the value costs no call stack.
package func reversingMaps(_ value: CBORValue) -> CBORValue {
  enum Work {
    case visit(CBORValue)
    /// Rebuild `container` from the last `count` values built.
    case rebuild(CBORValue, count: Int)
  }
  var work = [Work.visit(value)]
  var built: [CBORValue] = []
  while let next = work.popLast() {
    switch next {
    case .visit(let item):
      switch item {
      case .array(let elements):
        work.append(.rebuild(item, count: elements.count))
        work.append(contentsOf: elements.reversed().map(Work.visit))
      case .map(let map):
        work.append(.rebuild(item, count: map.count))
        work.append(contentsOf: map.entries.reversed().map { Work.visit($0.value) })
      case .tagged(_, let content):
        work.append(.rebuild(item, count: 1))
        work.append(.visit(content))
      default:
        built.append(item)
      }
    case .rebuild(let container, let count):
      let children = Array(built.suffix(count))
      built.removeLast(count)
      switch container {
      case .array:
        built.append(.array(children))
      case .map(let map):
        let entries = zip(map.entries, children).map { ($0.key, $1) }
        built.append(.map(try! CBORMap(entries.reversed())))
      case .tagged(let tag, _):
        built.append(.tagged(tag, children[0]))
      default:
        preconditionFailure("Only containers are rebuilt")
      }
    }
  }
  return built[0]
}

/// `text` as a CDDL text literal (RFC 9682 §2.2): `"` and `\` escaped, and every scalar outside printable ASCII
/// written as `\u{…}`.
package func cddlTextLiteral(_ text: String) -> String {
  var literal = "\""
  for scalar in text.unicodeScalars {
    switch scalar {
    case "\"", "\\": literal += "\\\(scalar)"
    case " "..."~": literal.unicodeScalars.append(scalar)
    default: literal += "\\u{\(String(scalar.value, radix: 16, uppercase: true))}"
    }
  }
  return literal + "\""
}

/// Mode 5 of design §10.5: a small input read as pairs of a repeat count and a fragment, grown into a schema and an instance with up to 1,000 choice alternatives, 150 map members and 1,000 nested named groups.
///
/// The caps keep one input far inside libFuzzer's timeout, and a validation of the largest instance within the steps of ``fuzzValidationOptions``, so that every size gets a verdict, and so does its copy with reversed maps. A member takes about 38 steps, and an alternative or a nested group 2. In a debug build with ASan, the fuzz job's build, the two reads of the schema cost the most: about 2.5 G instructions at the caps.
package func fuzzExpansion(_ input: UnsafeRawBufferPointer) -> (schema: String, instance: CBORValue) {
  var alternatives = 1
  var members = 0
  var depth = 0
  var index = 0
  while index + 1 < input.count {
    let repeats = Int(input[index]) + 1
    switch input[index + 1] % 3 {
    case 0: alternatives = min(alternatives + 40 * repeats, 1_000)
    case 1: members = min(members + 10 * repeats, 150)
    default: depth = min(depth + 40 * repeats, 1_000)
    }
    index += 2
  }

  var schema = "root = [choice, members, nest]\n"
  schema += "choice = " + (0..<alternatives).map(String.init).joined(separator: " / ") + "\n"
  schema += "members = {* (tstr => int // tstr => tstr)}\n"
  schema += "nest = [g0]\n"
  for level in 0..<depth {
    schema += "g\(level) = (g\(level + 1))\n"
  }
  schema += "g\(depth) = (int)\n"

  let entries = (0..<members).map { (CBORValue.text("k\($0)"), $0 % 2 == 0 ? CBORValue($0) : .text("v")) }
  let instance: CBORValue = [CBORValue(alternatives - 1), .map(try! CBORMap(entries)), [0]]
  return (schema, instance)
}
