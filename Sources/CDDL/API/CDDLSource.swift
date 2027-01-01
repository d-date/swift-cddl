/// One CDDL text, and the name that spans and diagnostics use for it (typically a file path).
public struct CDDLSource: Hashable, Sendable {
  /// Shown in ``CDDLSpan/source``. The library never opens it.
  public var name: String
  /// CDDL text (RFC 8610 Appendix B as updated by RFC 9682 Appendix A).
  public var text: String

  public init(name: String, text: String) {
    self.name = name
    self.text = text
  }
}
