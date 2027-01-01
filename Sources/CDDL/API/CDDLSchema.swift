import CBOR

#if canImport(FoundationEssentials)
  import FoundationEssentials
#else
  import Foundation
#endif

/// A CDDL data model, read once and then used for any number of validations.
///
/// Reading does all the work that does not depend on an instance: parsing, resolution, plugs,
/// generics, unwrap, enumerations, folding the RFC 9165 §2 operators, compiling regexps and ABNF,
/// and checking for left recursion. A schema that reads never reports a schema problem later.
/// It is an immutable value: share it across tasks.
public struct CDDLSchema: Sendable {
  let storage: SchemaStorage

  /// Reads one CDDL text. The prelude (RFC 8610 Appendix D) follows it.
  public init(
    _ text: String,
    name: String = "schema",
    options: CDDLSchemaOptions = CDDLSchemaOptions()
  ) throws(CDDLSchemaError) {
    try self.init(sources: [CDDLSource(name: name, text: text)], options: options)
  }

  /// Reads several texts as one specification, in order, with a line break between each, and the
  /// prelude after the last. Plugs join their choices in that order (RFC 8610 Appendix C).
  /// Module directives are comments here, as the grammar makes them.
  public init(sources: [CDDLSource], options: CDDLSchemaOptions = CDDLSchemaOptions()) throws(CDDLSchemaError) {
    storage = try compileSchema(sources, options: options)
  }

  /// The rule used when validation names none: the first rule that takes no generic parameters
  /// (RFC 8610 §2.2.4). `nil` when that rule is a group, which cannot be a root (§2.2.4).
  public var root: String? { storage.program.root }

  /// Checks that `value` matches the type rule `rule`, or ``root`` when `rule` is `nil`.
  ///
  /// Throws ``CDDLValidationError/mismatch(_:)`` when it does not match. Every other error means no
  /// verdict was reached, and callers should reject the value in that case too. Reading `value`
  /// costs one step per data item.
  @discardableResult
  public func validate(
    _ value: CBORValue,
    rule: String? = nil,
    options: CDDLValidationOptions = CDDLValidationOptions()
  ) throws(CDDLValidationError) -> CDDLMatch {
    try runValidation(storage, value: value, rule: rule, options: options)
  }

  /// Decodes exactly one CBOR data item, then validates it.
  ///
  /// `bytes.count` counts against ``CDDLValidationOptions/maxDecodedBytes`` before anything is
  /// decoded. Decoding uses swift-cbor's defaults with ``CDDLValidationOptions/maxDepth``; deeper
  /// nesting throws ``CDDLValidationError/limitExceeded(_:)`` with ``CDDLLimit/depth``. Duplicate
  /// keys, invalid UTF-8, malformed input and trailing bytes throw
  /// ``CDDLValidationError/invalidCBOR(_:)``: such bytes are not a data item (RFC 8949 §5.3.1, §5.6).
  @discardableResult
  public func validate(
    cbor bytes: some ContiguousBytes,
    rule: String? = nil,
    options: CDDLValidationOptions = CDDLValidationOptions()
  ) throws(CDDLValidationError) -> CDDLMatch {
    let (value, rest) = try decodeInstance(bytes, options: options)
    return try runValidation(storage, value: value, rule: rule, options: rest)
  }
}
