import CBOR

/// The way from the top-level value to one data item in it.
public struct CDDLPath: Hashable, Sendable, CustomStringConvertible {
  /// A minor release may add cases.
  @nonexhaustive
  public enum Component: Hashable, Sendable {
    /// An array element, from 0.
    case index(Int)
    /// The value of the map member with this key.
    case member(CBORValue)
    /// The key itself of the map member with this key.
    case memberKey(CBORValue)
    /// The content of a tag with this number.
    case tagContent(UInt64)
    /// What a control decoded from a string: `.cbor`, `.cborseq`, `.json`, `.b64u`, and so on.
    case decoded
  }

  public let components: [Component]

  /// `/1/4/"kid"`, with keys in diagnostic notation, truncated at 64 characters. For people.
  public var description: String {
    guard !components.isEmpty else { return "/" }
    var text = ""
    for component in components {
      text += "/"
      switch component {
      case .index(let index): text += String(index)
      case .member(let key): text += Self.notation(of: key)
      case .memberKey(let key): text += "key(\(Self.notation(of: key)))"
      case .tagContent(let tag): text += "#6.\(tag)"
      case .decoded: text += "decoded"
      }
    }
    return text
  }

  /// The key in diagnostic notation, its first 61 characters and `...` when it is longer than 64.
  private static func notation(of key: CBORValue) -> String {
    let notation = key.description
    guard notation.count > 64 else { return notation }
    return notation.prefix(61) + "..."
  }
}
