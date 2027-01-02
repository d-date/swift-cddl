import CBOR

#if canImport(FoundationEssentials)
  import FoundationEssentials
#else
  import Foundation
#endif

// The seams between the public API and the engine (design §5, §6).

/// The compiled schema behind a ``CDDLSchema``: one allocation that every copy of the schema shares, so a copy
/// costs one retain rather than one for each array of the program.
final class SchemaStorage: Sendable {
  let program: Program

  init(program: Program) {
    self.program = program
  }
}

/// Reads `sources` as one specification, with the prelude after the last: lexer, parser, resolver, lowering and
/// static checks (design §5).
func compileSchema(_ sources: [CDDLSource], options: CDDLSchemaOptions) throws(CDDLSchemaError) -> SchemaStorage {
  // TODO(0.1): run the pipeline of design §5. Until it exists, every schema fails to read.
  let span = sources.first.map { CDDLSpan(source: $0.name, utf8Offsets: 0..<0, line: 1, column: 1) }
  let diagnostic = CDDLDiagnostic(code: .unsupported, message: "The schema engine is not built yet", span: span)
  throw CDDLSchemaError(diagnostics: [diagnostic])
}

/// Matches `value` against the type rule `rule`, or the schema's root when `rule` is `nil` (design §6), within
/// `options`. For `validate(cbor:)`, `options.maxDecodedBytes` is what the top-level bytes left of the budget.
func runValidation(
  _ schema: SchemaStorage,
  value: CBORValue,
  rule: String?,
  options: CDDLValidationOptions
) throws(CDDLValidationError) -> CDDLMatch {
  let program = schema.program
  guard let rule = rule ?? program.root else { throw .noRoot }
  guard let node = program.typeRules[rule], !program.groupRules.contains(rule), !program.genericRules.contains(rule) else {
    throw .unknownRule(rule)
  }
  var machine = Machine(program: program, options: options)
  guard try machine.matches(value, node) else { throw .mismatch(machine.mismatch(rule: rule)) }
  return CDDLMatch(rule: rule)
}

/// The checks that `validate(cbor:)` makes before matching, then the one data item in `bytes`.
///
/// `bytes.count` is checked against ``CDDLValidationOptions/maxDecodedBytes`` before anything is decoded, and
/// spent from it: the options returned hold what is left for payloads. Decoding uses swift-cbor's defaults with
/// ``CDDLValidationOptions/maxDepth``. Nesting beyond it is ``CDDLLimit/depth``, and every other decoding error is
/// ``CDDLValidationError/invalidCBOR(_:)``.
func decodeInstance(
  _ bytes: some ContiguousBytes,
  options: CDDLValidationOptions
) throws(CDDLValidationError) -> (CBORValue, CDDLValidationOptions) {
  try withBytes(of: bytes) { (buffer) throws(CDDLValidationError) in
    let budget = options.decodedByteLimit
    guard buffer.count <= budget else { throw .limitExceeded(.decodedBytes) }
    let value: CBORValue
    do throws(CBORError) {
      value = try CBORValue(decoding: buffer, options: CBORDecodingOptions(maxDepth: Int(options.depthLimit)))
    } catch .nestingTooDeep {
      throw .limitExceeded(.depth)
    } catch {
      throw .invalidCBOR(error)
    }
    var rest = options
    rest.maxDecodedBytes = Int(budget) - buffer.count
    return (value, rest)
  }
}

/// `body` over the bytes of `bytes`, passing on the typed error that `withUnsafeBytes` would widen to `any Error`
/// (swift-cbor's `withBytes`).
func withBytes<T>(
  of bytes: some ContiguousBytes,
  _ body: (UnsafeRawBufferPointer) throws(CDDLValidationError) -> T
) throws(CDDLValidationError) -> T {
  var result: Result<T, CDDLValidationError>?
  bytes.withUnsafeBytes { buffer in result = Result { () throws(CDDLValidationError) in try body(buffer) } }
  return try result!.get()
}
