/// Why a schema could not be read. This version stops at the first error; a later minor release
/// may report more.
public struct CDDLSchemaError: Error, Hashable, Sendable, CustomStringConvertible {
  /// At least one.
  public let diagnostics: [CDDLDiagnostic]

  /// Each diagnostic's description, one per line.
  public var description: String {
    diagnostics.map(\.description).joined(separator: "\n")
  }
}
