/// A range of one source.
public struct CDDLSpan: Hashable, Sendable, CustomStringConvertible {
  /// ``CDDLSource/name``.
  public let source: String
  /// Byte offsets into the UTF-8 of the source text.
  public let utf8Offsets: Range<Int>
  /// Line of the first byte, from 1.
  public let line: Int
  /// Column of the first byte, from 1, counted in Unicode scalars.
  public let column: Int

  /// `source:line:column`.
  public var description: String { "\(source):\(line):\(column)" }
}
