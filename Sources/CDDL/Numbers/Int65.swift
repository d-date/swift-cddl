/// An integer in −2^64…2^64−1: what CBOR major types 0 and 1 carry, and the range of 0.1 integer literals and
/// range bounds (design §6.11.1). `Int128` would hold it, but it needs macOS 15.
struct Int65: Hashable, Comparable, Sendable {
  /// Major type 1: the value is `-1 - argument`. Otherwise major type 0: the value is `argument`.
  let negative: Bool
  /// The argument of the CBOR head (RFC 8949 §3), which holds either end of the range.
  let argument: UInt64

  static let min = Int65(negative: true, argument: .max)
  static let max = Int65(negative: false, argument: .max)

  init(negative: Bool, argument: UInt64) {
    self.negative = negative
    self.argument = argument
  }

  init(_ value: Int64) {
    self = value < 0 ? Int65(negative: true, argument: UInt64(-1 - value)) : Int65(negative: false, argument: UInt64(value))
  }

  static func < (a: Int65, b: Int65) -> Bool {
    guard a.negative == b.negative else { return a.negative }
    return a.negative ? a.argument > b.argument : a.argument < b.argument
  }

  /// The next integer up, or `nil` at ``max``.
  var successor: Int65? {
    if negative { return argument == 0 ? Int65(negative: false, argument: 0) : Int65(negative: true, argument: argument - 1) }
    return argument == .max ? nil : Int65(negative: false, argument: argument + 1)
  }

  /// The next integer down, or `nil` at ``min``.
  var predecessor: Int65? {
    if !negative { return argument == 0 ? Int65(negative: true, argument: 0) : Int65(negative: false, argument: argument - 1) }
    return argument == .max ? nil : Int65(negative: true, argument: argument + 1)
  }

  /// How the integer compares with `x`, exactly, without rounding either (design §6.9): negative when it is less,
  /// zero when equal, positive when greater; `nil` when `x` is NaN.
  func compare(_ x: Double) -> Int? {
    guard !x.isNaN else { return nil }
    // 2^64 and -2^64 are exact doubles, so these tests are exact.
    if x >= 18_446_744_073_709_551_616.0 { return -1 }
    if x < -18_446_744_073_709_551_616.0 { return 1 }
    // `floor` is an integer in -2^64..<2^64, which `Int65` holds exactly.
    let floor = x.rounded(.down)
    let whole: Int65
    if floor >= 0 {
      whole = Int65(negative: false, argument: UInt64(floor))
    } else if floor == -18_446_744_073_709_551_616.0 {
      whole = .min
    } else {
      whole = Int65(negative: true, argument: UInt64(-floor) - 1)
    }
    if self < whole { return -1 }
    if whole < self { return 1 }
    return floor == x ? 0 : -1
  }
}
