/// How ``CDDLSchema`` reads its sources.
public struct CDDLSchemaOptions: Hashable, Sendable {
  /// The most IR nodes and list slots that reading may allocate, checked before each allocation.
  /// Generic instances, values built by `.plus`, `.cat` and `.det`, regexp NFA states and ABNF
  /// grammar symbols all count. Values above `Int32.max` act as `Int32.max`.
  public var maxNodes: Int
  /// Far above the COSE, CWT, EAT, CoRIM and Cardano ledger schemas.
  public static let defaultMaxNodes = 1_000_000

  public init(maxNodes: Int = defaultMaxNodes) {
    self.maxNodes = maxNodes
  }

  /// ``maxNodes`` as reading counts it, in `0...Int32.max`, so the bound is the same whatever the width of `Int`.
  var nodeLimit: Int32 { Int32(clamping: max(0, maxNodes)) }
}
