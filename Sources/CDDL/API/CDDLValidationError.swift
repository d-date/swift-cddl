import CBOR

/// Why a validation did not succeed. Only ``mismatch(_:)`` is a verdict.
///
/// A minor release may add cases, so a `switch` needs `@unknown default`. Match the case, not
/// the text.
@nonexhaustive
public enum CDDLValidationError: Error, Hashable, Sendable, CustomStringConvertible {
  /// The value does not match.
  case mismatch(CDDLMismatch)
  /// No rule of that name, or the rule is a group or takes generic parameters.
  case unknownRule(String)
  /// No `rule` was given and the schema has no ``CDDLSchema/root``.
  case noRoot
  /// A bound of ``CDDLValidationOptions`` was reached, wherever it was reached: nesting deeper
  /// than ``CDDLValidationOptions/maxDepth`` in the top-level bytes is `.depth` too.
  case limitExceeded(CDDLLimit)
  /// The bytes given to `validate(cbor:)`, or a `.raw` item inside the value, are not one valid
  /// CBOR data item. Never ``CBORError/nestingTooDeep``, which is ``limitExceeded(_:)``.
  case invalidCBOR(CBORError)

  public var description: String {
    switch self {
    case .mismatch(let mismatch): mismatch.description
    case .unknownRule(let rule): "No type rule \(rule) that takes no generic parameters"
    case .noRoot: "No rule was given and the schema has no root"
    case .limitExceeded(.steps): "Stopped without a verdict at maxSteps"
    case .limitExceeded(.decodedBytes): "Stopped without a verdict at maxDecodedBytes"
    case .limitExceeded(.depth): "Stopped without a verdict at maxDepth"
    case .invalidCBOR(let error): "Not one valid CBOR data item: \(error)"
    }
  }
}

/// Which bound of ``CDDLValidationOptions`` stopped a validation. A minor release may add cases.
@nonexhaustive
public enum CDDLLimit: Hashable, Sendable {
  case steps, decodedBytes, depth
}
