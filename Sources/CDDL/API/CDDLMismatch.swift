/// Where and why a value does not match. Of all the alternatives that failed, this is the one that
/// reached deepest into the value, the usual way to report a failed PEG match. Which failure is
/// chosen may change in any release. `==` and `hash` ignore ``reason``.
public struct CDDLMismatch: Hashable, Sendable, CustomStringConvertible {
  /// The data item that did not match.
  public let path: CDDLPath
  /// The innermost rule outside the prelude whose definition contains ``span``.
  public let rule: String
  /// The schema expression the item did not match. A failure inside a prelude rule points at the
  /// use of that rule.
  public let span: CDDLSpan
  /// A sentence for people, not for matching. Not covered by SemVer.
  public let reason: String

  /// `path does not match rule at span: reason`.
  public var description: String { "\(path) does not match \(rule) at \(span): \(reason)" }

  public static func == (lhs: CDDLMismatch, rhs: CDDLMismatch) -> Bool {
    lhs.path == rhs.path && lhs.rule == rhs.rule && lhs.span == rhs.span
  }

  public func hash(into hasher: inout Hasher) {
    hasher.combine(path)
    hasher.combine(rule)
    hasher.combine(span)
  }
}
