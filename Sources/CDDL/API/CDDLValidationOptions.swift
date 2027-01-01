import CBOR

// TODO(0.1): measure B on the engine and replace the parenthesis with it and the MiB figure (design Q10).

/// How much work one validation may do before it stops without a verdict.
///
/// Memory: apart from the value passed in, one validation allocates at most about B bytes per
/// step for its own structures, plus up to about 110 times ``maxDecodedBytes`` for the items it
/// decodes (swift-cbor's stated worst case). B is measured on this release and stated here
/// (the 0.1 doc gives the measured number and the MiB figure for the defaults).
public struct CDDLValidationOptions: Hashable, Sendable {
  /// The most matching steps. A step is roughly one visit of a schema node, one map member or
  /// instance item examined, or one fixed chunk of string, regexp or grammar work. What counts as a
  /// step may change in a minor release. Values above `Int32.max` act as `Int32.max`.
  public var maxSteps: Int
  /// The most bytes, in total, that one validation decodes: the bytes given to `validate(cbor:)`,
  /// `.cbor` and `.cborseq` payloads and `.raw` items, and from 0.4 the JSON text given to
  /// `validate(json:)`, `.json` payloads, the RFC 9741 decoders and bignum magnitudes built for
  /// JSON numbers. Values above `Int32.max` act as `Int32.max`.
  public var maxDecodedBytes: Int
  /// The deepest nesting of anything the validator decodes itself: top-level CBOR or JSON, every
  /// payload and every `.raw` item. It also bounds the depth of map keys whose RFC 8949 §4.2.1 order
  /// is needed.
  public var maxDepth: Int

  /// About 25–75 ms at the 100–300 ns per step measured on a prototype. Recalibrated by the 0.2
  /// benchmarks.
  public static let defaultMaxSteps = 250_000
  /// A COSE message or an mdoc MSO is a few KB.
  public static let defaultMaxDecodedBytes = 65_536

  public init(
    maxSteps: Int = defaultMaxSteps,
    maxDecodedBytes: Int = defaultMaxDecodedBytes,
    maxDepth: Int = CBORDecodingOptions.defaultMaxDepth
  ) {
    self.maxSteps = maxSteps
    self.maxDecodedBytes = maxDecodedBytes
    self.maxDepth = maxDepth
  }

  // The bounds as validation counts them, in `0...Int32.max`, so that neither a verdict nor a limit depends on the
  // width of `Int` (design §6.13).

  var stepLimit: Int32 { Int32(clamping: max(0, maxSteps)) }
  var decodedByteLimit: Int32 { Int32(clamping: max(0, maxDecodedBytes)) }
  var depthLimit: Int32 { Int32(clamping: max(0, maxDepth)) }
}
