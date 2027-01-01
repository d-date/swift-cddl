/// An IEEE 754 binary format that CBOR encodes floats in (RFC 8949 §3.3), as the set of values it holds: `float16`,
/// `float32` and `float64` are value sets, whatever width an item was sent in (RFC 8610 §2.2.3, design §6.11.2).
enum FloatWidth: Int, Comparable, Sendable {
  case half = 16
  case single = 32
  case double = 64

  static func < (a: FloatWidth, b: FloatWidth) -> Bool { a.rawValue < b.rawValue }

  /// Whether this format holds the binary64 value with bit pattern `bits` exactly, subnormals included.
  ///
  /// Computed on the bits, so no `Float16` is needed (swift-cbor has to guard it on x86_64 macOS). An infinity is
  /// held by every format, and a NaN when its payload fits once padded with zeros on the right (RFC 8949 §5.6.1).
  func represents(_ bits: UInt64) -> Bool {
    let exponentBits: Int
    let significandBits: Int
    switch self {
    case .half: (exponentBits, significandBits) = (5, 10)
    case .single: (exponentBits, significandBits) = (8, 23)
    case .double: return true
    }
    let biased = Int(bits >> 52 & 0x7FF)
    let fraction = bits & (1 << 52 - 1)
    if biased == 0x7FF { return fraction.trailingZeroBitCount >= 52 - significandBits }
    // Zeros; every other binary64 subnormal lies far below both formats.
    if biased == 0 { return fraction == 0 }
    let exponent = biased - 1023
    let bias = 1 << (exponentBits - 1) - 1
    guard exponent <= bias, exponent >= 1 - bias - significandBits else { return false }
    // A normal value keeps `significandBits` bits after the point; a subnormal one fewer for each step below the
    // least normal exponent, `1 - bias`.
    let dropped = Swift.max(52 - significandBits, 53 - bias - significandBits - exponent)
    return (fraction | 1 << 52).trailingZeroBitCount >= dropped
  }
}

/// The binary64 bit pattern of `value`, which holds it exactly. A NaN keeps its sign and payload, placed where
/// binary64 keeps them: converting it to `Double` would quiet a signalling one.
func binary64Bits(of value: Float) -> UInt64 {
  guard value.isNaN else { return Double(value).bitPattern }
  let bits = UInt64(value.bitPattern)
  return (bits >> 31) << 63 | 0x7FF << 52 | (bits & 0x7F_FFFF) << 29
}
