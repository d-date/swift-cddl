/// One error found while reading a schema. `==` and `hash` ignore ``message``.
public struct CDDLDiagnostic: Hashable, Sendable, CustomStringConvertible {
  /// Match this, not ``message``. A minor release may add cases, so a `switch` needs
  /// `@unknown default`.
  @nonexhaustive
  public enum Code: Hashable, Sendable {
    /// Not RFC 8610 Appendix B as updated by RFC 9682 Appendix A, read as a PEG (Appendix A).
    /// This includes literals without a value, such as `h'0'` or `0x10.5`.
    case syntax
    /// Neither a rule, a generic parameter in scope, a prelude name, nor a socket (RFC 8610 §3.9).
    case undefinedName
    /// `=` for a name already defined with a different expression, prelude names included
    /// (RFC 8610 Appendix C, `assignt`).
    case duplicateRule
    /// A group where a type is needed or the reverse, `~` on a non-container, `/=` on a group.
    case kindMismatch
    /// Generic arguments that do not fit the parameters (RFC 8610 §3.10).
    case genericArguments
    /// A rule that reaches itself without consuming a data item or a member, or without moving to
    /// a shorter string: `t = t / int`, `t = tstr .join [t]`.
    case leftRecursion
    /// A control operator that no supported RFC defines (RFC 8610 §3.8).
    case unknownControl
    /// A control whose target or controller it does not accept, or a regexp, ABNF or `.printf`
    /// format that does not parse.
    case invalidControl
    /// Valid CDDL whose meaning the RFCs leave undefined (for example `0..10.0`, RFC 8610
    /// §2.2.2.1), or that this version cannot evaluate (a control not implemented yet,
    /// `tstr .cat tstr`, an integer literal beyond 64 bits before 0.3).
    case unsupported
    /// More than ``CDDLSchemaOptions/maxNodes``, or an integer literal wider than 4096 bits.
    case limitExceeded
    /// No source defines a rule (RFC 9682 §3.1).
    case noRules
  }

  public let code: Code
  /// A sentence for people, not for matching. Not covered by SemVer.
  public let message: String
  /// Where the problem is. `nil` only for ``Code/noRules``.
  public let span: CDDLSpan?

  /// `source:line:column: error: message`.
  public var description: String {
    guard let span else { return "error: \(message)" }
    return "\(span): error: \(message)"
  }

  public static func == (lhs: CDDLDiagnostic, rhs: CDDLDiagnostic) -> Bool {
    lhs.code == rhs.code && lhs.span == rhs.span
  }

  public func hash(into hasher: inout Hasher) {
    hasher.combine(code)
    hasher.combine(span)
  }
}
