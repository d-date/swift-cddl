/// What a successful validation found.
public struct CDDLMatch: Hashable, Sendable {
  /// The rule that matched: the one given, or ``CDDLSchema/root``.
  public let rule: String
}
