// The value sets of the IR's scalar type nodes (design §5.7, §6.11). Ranges stay sorted and merged, so that a union
// of equal sets does not grow. Nothing needs two nodes for one set to compare equal (choices are deduplicated by ID),
// and they may not: a float set keeps the ranges its width already holds.

/// The integers a type matches: integer literals and ranges (RFC 8610 §2.2.2.1, design §6.11.1). A set holds
/// integers of major types 0 and 1 only: a bignum matches none (Q4), and no float does (§2.2.1).
struct IntegerSet: Hashable, Sendable {
  /// Sorted and disjoint, with no two ranges next to each other.
  private(set) var ranges: [ClosedRange<Int65>] = []

  /// The empty set.
  init() {}

  /// The literal `value`.
  init(_ value: Int65) {
    ranges = [value...value]
  }

  /// `lower..upper`, or `lower...upper` when `exclusive` (RFC 8610 §2.2.2.1). Empty when `lower > upper`, on
  /// purpose (design §6.11.1).
  init(_ lower: Int65, _ upper: Int65, exclusive: Bool) {
    guard let upper = exclusive ? upper.predecessor : upper, lower <= upper else { return }
    ranges = [lower...upper]
  }

  /// The one integer in the set, if it holds exactly one.
  var single: Int65? {
    guard ranges.count == 1, ranges[0].lowerBound == ranges[0].upperBound else { return nil }
    return ranges[0].lowerBound
  }

  /// The union of `sets`, in one sort of all their ranges: a choice of k literals takes O(k log k), where k
  /// pairwise unions would take Θ(k² log k) (design §5.6, §6.13).
  init(unionOf sets: [IntegerSet]) {
    ranges = merging(sets.flatMap(\.ranges)) { $0.successor == $1 }
  }

  func contains(_ value: Int65) -> Bool { rangesContain(ranges, value) }
}

/// The floats a type matches (design §6.11.2): literals and ranges by IEEE value, so `0.0` matches `-0.0` and no NaN
/// is in any range, and `float16`, `float32` and `float64` as the values each format holds.
struct FloatSet: Hashable, Sendable {
  /// Every value this format holds is in the set.
  private(set) var width: FloatWidth?
  /// Sorted and disjoint, with no two ranges next to each other. No bound is NaN or `-0.0`.
  private(set) var ranges: [ClosedRange<Double>] = []

  /// The empty set.
  init() {}

  /// `float16`, `float32` or `float64` (`#7.25`, `#7.26`, `#7.27`).
  init(width: FloatWidth) {
    self.width = width
  }

  /// The literal `value`, which is never NaN (the grammar has no NaN, and an overflowing literal reads as an
  /// infinity).
  init(_ value: Double) {
    self.init(value, value, exclusive: false)
  }

  /// `lower..upper`, or `lower...upper` when `exclusive` (RFC 8610 §2.2.2.1). Empty when `lower > upper`.
  init(_ lower: Double, _ upper: Double, exclusive: Bool) {
    // `x < -inf` holds for no x, yet `-inf.nextDown` is `-inf`.
    guard !(exclusive && upper == -.infinity) else { return }
    let upper = exclusive ? upper.nextDown : upper
    guard lower <= upper else { return }
    // -0.0 and 0.0 are one IEEE value: keep one of them, so that equal sets compare equal.
    ranges = [(lower == 0 ? 0 : lower)...(upper == 0 ? 0 : upper)]
  }

  /// The one float in the set, if it holds exactly one.
  var single: Double? {
    guard width == nil, ranges.count == 1, ranges[0].lowerBound == ranges[0].upperBound else { return nil }
    return ranges[0].lowerBound
  }

  /// The union of `sets`, in one sort of all their ranges, as ``IntegerSet/init(unionOf:)``.
  init(unionOf sets: [FloatSet]) {
    width = sets.compactMap(\.width).max()
    ranges = merging(sets.flatMap(\.ranges)) { $0.nextUp == $1 }
  }

  /// Whether the float with binary64 bit pattern `bits` is in the set.
  func contains(bits: UInt64) -> Bool {
    if let width, width.represents(bits) { return true }
    let value = Double(bitPattern: bits)
    return !value.isNaN && rangesContain(ranges, value)
  }
}

/// Simple values of major type 7 (RFC 8949 §3.3), 0...255: `#7.n`, and `false`, `true`, `null` and `undefined`,
/// which are 20...23.
struct SimpleSet: Hashable, Sendable {
  /// Bit `n & 63` of word `n >> 6` stands for simple value n.
  private var words = SIMD4<UInt64>()

  /// The empty set.
  init() {}

  init(_ values: ClosedRange<UInt8>) {
    for value in values {
      words[Int(value >> 6)] |= 1 << (value & 63)
    }
  }

  /// The one simple value in the set, if it holds exactly one.
  var single: UInt8? {
    guard words.indices.reduce(0, { $0 + words[$1].nonzeroBitCount }) == 1 else { return nil }
    let word = words.indices.first { words[$0] != 0 }!
    return UInt8(word << 6 + words[word].trailingZeroBitCount)
  }

  func union(_ other: SimpleSet) -> SimpleSet {
    var set = SimpleSet()
    set.words = words | other.words
    return set
  }

  func contains(_ value: UInt8) -> Bool { words[Int(value >> 6)] & 1 << (value & 63) != 0 }
}

/// `ranges` sorted and disjoint, merging ranges that overlap or, by `adjacent(upper, lower)`, touch.
private func merging<Bound: Comparable>(
  _ ranges: [ClosedRange<Bound>],
  adjacent: (Bound, Bound) -> Bool
) -> [ClosedRange<Bound>] {
  var merged: [ClosedRange<Bound>] = []
  for range in ranges.sorted(by: { $0.lowerBound < $1.lowerBound }) {
    if let last = merged.last, range.lowerBound <= last.upperBound || adjacent(last.upperBound, range.lowerBound) {
      merged[merged.count - 1] = last.lowerBound...Swift.max(last.upperBound, range.upperBound)
    } else {
      merged.append(range)
    }
  }
  return merged
}

/// Whether one of `ranges`, sorted and disjoint, holds `value`: a binary search.
private func rangesContain<Bound: Comparable>(_ ranges: [ClosedRange<Bound>], _ value: Bound) -> Bool {
  var low = 0
  var high = ranges.count
  while low < high {
    let middle = (low + high) / 2
    if ranges[middle].upperBound < value { low = middle + 1 } else { high = middle }
  }
  return low < ranges.count && ranges[low].contains(value)
}
