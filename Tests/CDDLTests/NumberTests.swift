import CBOR
import Testing

@testable import CDDL

/// Design §6.11 and §5.7: integers without `Int128`, float widths as value sets, representation types and
/// occurrence bounds, as the IR holds them.
@Suite struct NumberTests {
  // MARK: Integers (design §6.11.1)

  static let order: [(Int65, Int65)] = [
    /// RFC 8949 §3.1: -2^64, the least major type 1 integer, is below -1.
    (.min, Int65(-1)),
    /// -1 is major type 1 with argument 0, below 0 of major type 0.
    (Int65(-1), Int65(0)),
    /// Within major type 1 a larger argument is a smaller integer.
    (Int65(-3), Int65(-2)),
    /// 2^64 - 1, the greatest major type 0 integer.
    (Int65(0), .max),
  ]

  @Test(arguments: order)
  func integersOrder(lower: Int65, upper: Int65) {
    #expect(lower < upper)
    #expect(!(upper < lower))
  }

  @Test func successorAndPredecessorStopAtTheEnds() {
    #expect(Int65.max.successor == nil)
    #expect(Int65.min.predecessor == nil)
    #expect(Int65(-1).successor == Int65(0))
    #expect(Int65(0).predecessor == Int65(-1))
    #expect(Int65.min.successor == Int65(negative: true, argument: .max - 1))
    #expect(Int65.max.predecessor == Int65(negative: false, argument: .max - 1))
  }

  static let comparisons: [(Int65, Double, Int?)] = [
    /// Design §6.9: equal at zero, whichever zero.
    (Int65(0), 0.0, 0),
    (Int65(0), -0.0, 0),
    /// A fraction is never equal to an integer.
    (Int65(0), 0.5, -1),
    (Int65(1), 0.5, 1),
    (Int65(-1), -0.5, -1),
    (Int65(-1), -1.5, 1),
    (Int65(-2), -1.5, -1),
    (Int65(5), 5.000_000_000_000_001, -1),
    /// 2^53 + 1 has no double; comparing in `Double` would call it equal to 2^53.
    (Int65(9_007_199_254_740_993), 9_007_199_254_740_992.0, 1),
    /// 2^64 is above every integer of major type 0.
    (.max, 18_446_744_073_709_551_616.0, -1),
    /// 2^64 - 2048, the greatest double below 2^64.
    (.max, 18_446_744_073_709_549_568.0, 1),
    (Int65(negative: false, argument: 18_446_744_073_709_549_568), 18_446_744_073_709_549_568.0, 0),
    /// -2^64 is a double and an integer of major type 1.
    (.min, -18_446_744_073_709_551_616.0, 0),
    (.min, (-18_446_744_073_709_551_616.0).nextDown, 1),
    (Int65(negative: true, argument: .max - 1), -18_446_744_073_709_551_616.0, 1),
    (Int65(Int64.min), -9_223_372_036_854_775_808.0, 0),
    /// Infinities are beyond every integer.
    (.max, .infinity, -1),
    (.min, -.infinity, 1),
    /// NaN does not compare (design §6.9).
    (Int65(0), .nan, nil),
  ]

  @Test(arguments: comparisons)
  func integersCompareWithDoublesExactly(integer: Int65, double: Double, expected: Int?) {
    #expect(integer.compare(double).map { $0.signum() } == expected)
  }

  static let integerSets: [(IntegerSet, Int65, Bool)] = [
    /// RFC 8610 §2.2.2.1: `..` includes the upper bound; the edge of one-byte arguments.
    (IntegerSet(Int65(0), Int65(23), exclusive: false), Int65(23), true),
    (IntegerSet(Int65(0), Int65(23), exclusive: false), Int65(24), false),
    (IntegerSet(Int65(24), Int65(255), exclusive: false), Int65(24), true),
    (IntegerSet(Int65(24), Int65(255), exclusive: false), Int65(23), false),
    (IntegerSet(Int65(24), Int65(255), exclusive: false), Int65(256), false),
    (IntegerSet(Int65(0), Int65(65_535), exclusive: false), Int65(65_535), true),
    (IntegerSet(Int65(0), Int65(65_535), exclusive: false), Int65(65_536), false),
    /// `...` excludes it: the edge of four-byte arguments.
    (IntegerSet(Int65(0), Int65(4_294_967_296), exclusive: true), Int65(4_294_967_295), true),
    (IntegerSet(Int65(0), Int65(4_294_967_296), exclusive: true), Int65(4_294_967_296), false),
    /// Design §6.11.1: the whole of major type 0, and the same range without 2^64 - 1.
    (IntegerSet(Int65(0), .max, exclusive: false), .max, true),
    (IntegerSet(Int65(0), .max, exclusive: true), .max, false),
    (IntegerSet(Int65(0), .max, exclusive: true), Int65(negative: false, argument: .max - 1), true),
    /// 2^63, beyond `Int64`.
    (IntegerSet(Int65(negative: false, argument: 9_223_372_036_854_775_808)), Int65(negative: false, argument: 9_223_372_036_854_775_808), true),
    (IntegerSet(Int65(negative: false, argument: 9_223_372_036_854_775_808)), Int65(Int64.max), false),
    /// -2^63 - 1, below `Int64`.
    (IntegerSet(Int65(negative: true, argument: 9_223_372_036_854_775_808)), Int65(Int64.min), false),
    /// Negative edges of one- and two-byte arguments.
    (IntegerSet(Int65(-24), Int65(-1), exclusive: false), Int65(-24), true),
    (IntegerSet(Int65(-24), Int65(-1), exclusive: false), Int65(-25), false),
    (IntegerSet(Int65(-24), Int65(-1), exclusive: false), Int65(0), false),
    (IntegerSet(Int65(-65_536), Int65(-257), exclusive: false), Int65(-257), true),
    (IntegerSet(Int65(-65_536), Int65(-257), exclusive: false), Int65(-256), false),
    (IntegerSet(Int65(-65_536), Int65(-257), exclusive: false), Int65(-65_537), false),
    /// -2^64, the least integer of major type 1.
    (IntegerSet(.min, .min, exclusive: false), .min, true),
    (IntegerSet(.min, .min, exclusive: false), Int65(negative: true, argument: .max - 1), false),
    /// `x...x` is empty, even at -2^64 where x - 1 does not exist.
    (IntegerSet(.min, .min, exclusive: true), .min, false),
    /// Across zero.
    (IntegerSet(Int65(-1), Int65(0), exclusive: false), Int65(-1), true),
    (IntegerSet(Int65(-1), Int65(0), exclusive: false), Int65(0), true),
    (IntegerSet(Int65(-1), Int65(0), exclusive: false), Int65(1), false),
    /// Design §6.11.1: `lower > upper` is empty on purpose.
    (IntegerSet(Int65(5), Int65(3), exclusive: false), Int65(4), false),
  ]

  @Test(arguments: integerSets)
  func integerSetsHoldTheirBounds(set: IntegerSet, value: Int65, expected: Bool) {
    #expect(set.contains(value) == expected)
  }

  static let integerUnions: [(IntegerSet, IntegerSet, IntegerSet)] = [
    /// `1 / 2` is `1..2`: adjacent values merge.
    (IntegerSet(Int65(1)), IntegerSet(Int65(2)), IntegerSet(Int65(1), Int65(2), exclusive: false)),
    /// Overlapping ranges merge.
    (
      IntegerSet(Int65(0), Int65(10), exclusive: false), IntegerSet(Int65(5), Int65(20), exclusive: false),
      IntegerSet(Int65(0), Int65(20), exclusive: false)
    ),
    /// No overflow at 2^64 - 1.
    (IntegerSet(.max), IntegerSet(Int65(negative: false, argument: .max - 1)), IntegerSet(Int65(negative: false, argument: .max - 1), .max, exclusive: false)),
    /// -1 and 0 are adjacent across the two major types.
    (IntegerSet(Int65(-1)), IntegerSet(Int65(0)), IntegerSet(Int65(-1), Int65(0), exclusive: false)),
    /// Design §5.6: a choice of a value with itself does not grow.
    (IntegerSet(Int65(7)), IntegerSet(Int65(7)), IntegerSet(Int65(7))),
    (IntegerSet(Int65(7)), IntegerSet(), IntegerSet(Int65(7))),
  ]

  @Test(arguments: integerUnions)
  func integerSetsUniteIntoOneForm(a: IntegerSet, b: IntegerSet, union: IntegerSet) {
    #expect(a.union(b) == union)
    #expect(b.union(a) == union)
  }

  @Test func disjointIntegerSetsKeepTheirGaps() {
    let set = IntegerSet(Int65(3)).union(IntegerSet(.min)).union(IntegerSet(Int65(-1), Int65(1), exclusive: false))
    #expect(set.ranges == [Int65.min...Int65.min, Int65(-1)...Int65(1), Int65(3)...Int65(3)])
    #expect(!set.contains(Int65(2)))
    #expect(!set.contains(Int65(-2)))
    #expect(set.single == nil)
    #expect(IntegerSet(Int65(3)).single == Int65(3))
  }

  // MARK: Float widths (design §6.11.2)

  static let widths: [(UInt64, Bool, Bool)] = [
    /// RFC 8949 §3.3: both zeros are in every width.
    ((0.0).bitPattern, true, true),
    ((-0.0).bitPattern, true, true),
    ((1.0).bitPattern, true, true),
    /// The greatest binary16, and the integers just above it.
    ((65_504.0).bitPattern, true, true),
    ((65_505.0).bitPattern, false, true),
    ((65_520.0).bitPattern, false, true),
    /// 2^15 is binary16's greatest exponent; 2^16 is beyond it.
    ((32_768.0).bitPattern, true, true),
    ((65_536.0).bitPattern, false, true),
    /// The least normal binary16, 2^-14, and the greatest subnormal, 2^-14 - 2^-24.
    ((0x1p-14).bitPattern, true, true),
    ((0x1p-14 - 0x1p-24).bitPattern, true, true),
    /// The least subnormal binary16, 2^-24, then 2^-25 and 1.5 * 2^-24, which it cannot hold.
    ((0x1p-24).bitPattern, true, true),
    ((0x1p-25).bitPattern, false, true),
    ((0x1.8p-24).bitPattern, false, true),
    ((0x1.8p-23).bitPattern, true, true),
    /// binary16 keeps 10 bits after the point, binary32 23.
    ((1 + 0x1p-10).bitPattern, true, true),
    ((1 + 0x1p-11).bitPattern, false, true),
    ((1 + 0x1p-23).bitPattern, false, true),
    ((1 + 0x1p-24).bitPattern, false, false),
    /// The greatest binary32, and the next double up.
    (Double(Float.greatestFiniteMagnitude).bitPattern, false, true),
    (Double(Float.greatestFiniteMagnitude).nextUp.bitPattern, false, false),
    ((0x1p127).bitPattern, false, true),
    ((0x1p128).bitPattern, false, false),
    /// The least normal binary32, 2^-126, and the least subnormal, 2^-149.
    ((0x1p-126).bitPattern, false, true),
    ((0x1p-149).bitPattern, false, true),
    ((0x1.8p-148).bitPattern, false, true),
    ((0x1p-150).bitPattern, false, false),
    ((0x1.8p-149).bitPattern, false, false),
    /// 0.1 is in no width narrower than binary64; nor are binary64 subnormals and its greatest value.
    ((0.1).bitPattern, false, false),
    ((0x1p-1074).bitPattern, false, false),
    (Double.greatestFiniteMagnitude.bitPattern, false, false),
    /// Infinities are in every width.
    (Double.infinity.bitPattern, true, true),
    ((-Double.infinity).bitPattern, true, true),
    /// RFC 8949 §5.6.1: a NaN is in a width when its payload fits, padded with zeros on the right.
    (0x7FF8_0000_0000_0000, true, true),
    (0xFFF8_0000_0000_0000, true, true),
    /// binary16 keeps payload bits 51 to 42, binary32 bits 51 to 29.
    (0x7FF8_0400_0000_0000, true, true),
    (0x7FF8_0200_0000_0000, false, true),
    (0x7FF8_0000_2000_0000, false, true),
    (0x7FF8_0000_1000_0000, false, false),
    (0x7FF0_0000_0000_0001, false, false),
  ]

  @Test(arguments: widths)
  func widthsHoldExactValues(bits: UInt64, half: Bool, single: Bool) {
    #expect(FloatWidth.half.represents(bits) == half)
    #expect(FloatWidth.single.represents(bits) == single)
    #expect(FloatWidth.double.represents(bits))
  }

  /// The binary16 value of `bits`, decoded by hand so the test needs no `Float16`.
  static func half(_ bits: UInt16) -> Double {
    let exponent = Int(bits >> 10 & 0x1F)
    let fraction = Int(bits & 0x3FF)
    let magnitude =
      exponent == 0
      ? Double(sign: .plus, exponent: -24, significand: Double(fraction))
      : Double(sign: .plus, exponent: exponent - 25, significand: Double(fraction | 0x400))
    return bits & 0x8000 == 0 ? magnitude : -magnitude
  }

  @Test func everyFiniteBinary16IsHalfAndItsNeighboursAreNot() {
    var misses: [UInt16] = []
    for bits in UInt16(0)...UInt16.max where bits & 0x7C00 != 0x7C00 {
      let value = Self.half(bits)
      if !FloatWidth.half.represents(value.bitPattern) || FloatWidth.half.represents(value.nextUp.bitPattern) {
        misses.append(bits)
      }
    }
    #expect(misses.isEmpty)
  }

  @Test func binary32AgreesWithFloat() {
    // SplitMix64, seeded, so a failure reproduces.
    var state: UInt64 = 0x9E37_79B9_7F4A_7C15
    var misses: [UInt32] = []
    for _ in 0..<100_000 {
      state &+= 0x9E37_79B9_7F4A_7C15
      var z = state
      z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
      z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
      let float = Float(bitPattern: UInt32(truncatingIfNeeded: z ^ (z >> 31)))
      let bits = binary64Bits(of: float)
      let neighbourFits = float.isFinite && FloatWidth.single.represents(Double(float).nextUp.bitPattern)
      if !FloatWidth.single.represents(bits) || neighbourFits || (float.isNaN != Double(bitPattern: bits).isNaN) {
        misses.append(float.bitPattern)
      }
    }
    #expect(misses.isEmpty)
  }

  @Test func floatBitsKeepNaNPayloads() {
    /// RFC 8949 §5.6.1: the sign and payload, placed where binary64 keeps them; a signalling NaN stays one.
    #expect(binary64Bits(of: Float(bitPattern: 0x7FA0_0001)) == 0x7FF4_0000_2000_0000)
    #expect(binary64Bits(of: Float(bitPattern: 0xFFC0_0000)) == 0xFFF8_0000_0000_0000)
    #expect(binary64Bits(of: -0.0) == (-0.0).bitPattern)
    #expect(binary64Bits(of: .leastNonzeroMagnitude) == (0x1p-149).bitPattern)
  }

  // MARK: Float sets (design §6.11.2)

  static let floatSets: [(FloatSet, Double, Bool)] = [
    /// A literal matches its value only.
    (FloatSet(1.5), 1.5, true),
    (FloatSet(1.5), 1.5.nextUp, false),
    /// IEEE values: `0.0` matches -0.0 and the reverse.
    (FloatSet(0.0), -0.0, true),
    (FloatSet(-0.0), 0.0, true),
    /// RFC 8610 §2.2.2.1: `..` includes both bounds.
    (FloatSet(0.0, 1.0, exclusive: false), -0.0, true),
    (FloatSet(0.0, 1.0, exclusive: false), 1.0, true),
    (FloatSet(0.0, 1.0, exclusive: false), 1.0.nextUp, false),
    (FloatSet(0.0, 1.0, exclusive: false), -0x1p-1074, false),
    /// `...` excludes the upper one.
    (FloatSet(0.0, 1.0, exclusive: true), 1.0, false),
    (FloatSet(0.0, 1.0, exclusive: true), 1.0.nextDown, true),
    /// -0.0 is not below 0.0.
    (FloatSet(-1.0, 0.0, exclusive: true), -0.0, false),
    (FloatSet(-1.0, 0.0, exclusive: true), -0x1p-1074, true),
    /// An overflowing literal reads as an infinity (design §6.11.2).
    (FloatSet(0.0, .infinity, exclusive: false), .infinity, true),
    (FloatSet(0.0, .infinity, exclusive: true), .infinity, false),
    (FloatSet(0.0, .infinity, exclusive: true), .greatestFiniteMagnitude, true),
    (FloatSet(-.infinity, 0.0, exclusive: false), -.infinity, true),
    /// Nothing is below -infinity.
    (FloatSet(-.infinity, -.infinity, exclusive: true), -.infinity, false),
    /// `lower > upper` is empty.
    (FloatSet(2.0, 1.0, exclusive: false), 1.5, false),
    /// No NaN is in any range.
    (FloatSet(-.infinity, .infinity, exclusive: false), .nan, false),
    /// RFC 8610 §2.2.3: float16, float32 and float64 are value sets, whatever the width on the wire.
    (FloatSet(width: .half), 65_504.0, true),
    (FloatSet(width: .half), 65_505.0, false),
    (FloatSet(width: .half), .nan, true),
    (FloatSet(width: .single), 65_505.0, true),
    (FloatSet(width: .single), 0.1, false),
    (FloatSet(width: .double), 0.1, true),
    (FloatSet(), 0.0, false),
  ]

  @Test(arguments: floatSets)
  func floatSetsMatchByValue(set: FloatSet, value: Double, expected: Bool) {
    #expect(set.contains(bits: value.bitPattern) == expected)
  }

  @Test func floatSetsUniteIntoOneForm() {
    /// `float16-32` is float32, `float` float64 (RFC 8610 Appendix D).
    #expect(FloatSet(width: .half).union(FloatSet(width: .single)) == FloatSet(width: .single))
    #expect(FloatSet(width: .double).union(FloatSet(width: .half)) == FloatSet(width: .double))
    #expect(FloatSet(0.0, 1.0, exclusive: false).union(FloatSet(1.0, 2.0, exclusive: false)) == FloatSet(0.0, 2.0, exclusive: false))
    /// `-1.0...0.0` and `0.0..1.0` touch at the two zeros.
    #expect(FloatSet(-1.0, 0.0, exclusive: true).union(FloatSet(0.0, 1.0, exclusive: false)) == FloatSet(-1.0, 1.0, exclusive: false))
    #expect(FloatSet(-0.0) == FloatSet(0.0))
    let mixed = FloatSet(width: .half).union(FloatSet(0.1))
    #expect(mixed.contains(bits: (0.1).bitPattern))
    #expect(mixed.contains(bits: (0.5).bitPattern))
    #expect(!mixed.contains(bits: (0.2).bitPattern))
    #expect(FloatSet(0.1).single == 0.1)
    #expect(mixed.single == nil)
    #expect(FloatSet(0.0, 1.0, exclusive: false).single == nil)
  }

  // MARK: Simple values and representation types (design §6.11.3)

  @Test func simpleSetsAreBitSets() {
    let constants = SimpleSet(20...23)
    #expect(constants.contains(20))
    #expect(constants.contains(23))
    #expect(!constants.contains(24))
    #expect(constants.single == nil)
    #expect(SimpleSet(255...255).single == 255)
    #expect(SimpleSet(0...0).union(SimpleSet(64...64)).contains(64))
    #expect(!SimpleSet().contains(0))
  }

  static let representations: [(UInt8, UInt64?, TypeNode?)] = [
    /// RFC 8610 §2.2.3: `#0` without a number is major type 0.
    (0, nil, .majors(1)),
    (7, nil, .majors(0x80)),
    /// `#0.n` for n up to 23 is {n}; 24 to 27 what 1, 2, 4 or 8 bytes hold.
    (0, 5, .head(major: 0, ai: 5)),
    (1, 24, .head(major: 1, ai: 24)),
    (5, 27, .head(major: 5, ai: 27)),
    /// 28 to 30 are reserved: nothing can be sent so.
    (0, 28, .never),
    (3, 30, .never),
    /// 31 is indefinite length: every string, array and map, and no integer.
    (0, 31, .never),
    (1, 31, .never),
    (2, 31, .majors(1 << 2)),
    (5, 31, .majors(1 << 5)),
    /// Design §6.11.3: n above 31 is a syntax error for major types 0 to 5.
    (0, 32, nil),
    (4, 1000, nil),
    /// Erratum 6575: `#6.n` is tag number n, so n may exceed 31.
    (6, 1001, .tag(.value(1001), content: nil)),
    (6, nil, .majors(1 << 6)),
    /// `#7.n`: simple values 0 to 23 and 32 to 255, 20 to 23 being false, true, null and undefined.
    (7, 0, .simple(SimpleSet(0...0))),
    (7, 22, .simple(SimpleSet(22...22))),
    (7, 32, .simple(SimpleSet(32...32))),
    (7, 255, .simple(SimpleSet(255...255))),
    /// `#7.24` is the simple values sent in two bytes.
    (7, 24, .simple(SimpleSet(32...255))),
    /// `#7.25` to `#7.27` are float16, float32 and float64.
    (7, 25, .floats(FloatSet(width: .half))),
    (7, 26, .floats(FloatSet(width: .single))),
    (7, 27, .floats(FloatSet(width: .double))),
    /// 28 to 31, and beyond 255, are empty.
    (7, 28, .never),
    (7, 31, .never),
    (7, 256, .never),
  ]

  @Test(arguments: representations)
  func representationTypesAreValueSets(major: UInt8, n: UInt64?, node: TypeNode?) {
    #expect(TypeNode.representation(major: major, n) == node)
  }

  static let headArguments: [(UInt8, ClosedRange<UInt64>)] = [
    /// RFC 8949 §3: additional information below 24 is the argument itself.
    (0, 0...0),
    (23, 23...23),
    /// 24 to 27: an argument in 1, 2, 4 or 8 bytes, so `#0.24` holds 1 (design §6.11.3).
    (24, 0...0xFF),
    (25, 0...0xFFFF),
    (26, 0...0xFFFF_FFFF),
    (27, 0...UInt64.max),
  ]

  @Test(arguments: headArguments)
  func additionalInformationBoundsTheArgument(ai: UInt8, arguments: ClosedRange<UInt64>) {
    #expect(TypeNode.headArguments(ai) == arguments)
  }

  // MARK: Occurrences (design §5.7)

  static let occurrences: [(UInt64, UInt64?, Occurrence)] = [
    /// RFC 8610 §3.2: no indicator is `1*1`, `?` is `0*1`, `*` is `0*` and `+` is `1*`.
    (1, 1, .bounds(min: 1, max: 1)),
    (0, 1, .bounds(min: 0, max: 1)),
    (0, nil, .bounds(min: 0, max: -1)),
    (1, nil, .bounds(min: 1, max: -1)),
    /// DT-14: `0*0` is the empty sequence.
    (0, 0, .empty),
    /// `n > m` matches nothing; tested before `m == 0`.
    (5, 0, .never),
    (3, 2, .never),
    /// Design §5.7: compared before clamping, so the bounds do not both become `Int32.max`.
    (2_147_483_648, 2_147_483_647, .never),
    (4_294_967_296, 4_294_967_295, .never),
    /// Clamped to `Int32.max`, never wrapped.
    (2_147_483_648, 2_147_483_648, .bounds(min: .max, max: .max)),
    (2_147_483_647, .max, .bounds(min: .max, max: .max)),
    (0, 4_294_967_296, .bounds(min: 0, max: .max)),
    (.max, nil, .bounds(min: .max, max: -1)),
  ]

  @Test(arguments: occurrences)
  func occurrencesNormalise(min: UInt64, max: UInt64?, occurrence: Occurrence) {
    #expect(Occurrence(min: min, max: max) == occurrence)
  }

  /// Design §10.1: `{ 2147483648*2147483647 (? x: int) }` lowers to a map whose group is `.never`, on every platform.
  @Test func anImpossibleOccurrenceIsNeverBeforeClamping() {
    var program = Program()
    let origin = Origin(span: -1, rule: 0)
    program.strings.append(Array("x".utf8))
    let key = program.addType(.text(0), origin)
    let int = program.addType(.majors(0b11), origin)
    let entry = program.addGroup(.entry(key: key, cut: true, value: int, occurrence: Occurrence(min: 0, max: 1)), origin)
    let group = program.addGroup(.repetition(Occurrence(min: 2_147_483_648, max: 2_147_483_647), body: entry), origin)
    let map = program.addType(.map(group), origin)

    #expect(program.groups[Int(entry)] == .entry(key: key, cut: true, value: int, min: 0, max: 1))
    #expect(program.groups[Int(group)] == .never)
    #expect(program.types[Int(map)] == .map(group))
    #expect(program.keyOrderNeeded == [false, false])
    // Had the bounds been clamped first, both would be `Int32.max`, which an occurrence can meet.
    let clamped = GroupNode.repetition(Occurrence(min: 2_147_483_648, max: 2_147_483_648), body: entry)
    #expect(clamped == .repetition(min: .max, max: .max, body: entry))
    #expect(GroupNode.entry(key: nil, cut: false, value: int, occurrence: Occurrence(min: 0, max: 0)) == .empty)
  }

  // MARK: Program

  @Test func memoKeysStayDistinctWhateverTheWidthOfInt() {
    let keys = [
      MemoKey(node: 1, item: 5), MemoKey(node: 2, item: 5), MemoKey(node: 5, item: 1),
      MemoKey(node: 1, item: 5, position: 1), MemoKey(node: .max, item: .max, position: .max),
    ]
    let memo = Dictionary(uniqueKeysWithValues: keys.enumerated().map { ($1, $0) })
    #expect(memo.count == keys.count)
    #expect(memo[MemoKey(node: 2, item: 5)] == 1)
  }

  @Test func literalsFollowReferences() {
    var program = Program()
    let origin = Origin(span: 0, rule: 0)
    program.strings = [Array("kid".utf8), [1, 2]]
    let five = program.addType(.integers(IntegerSet(Int65(5))), origin)
    let alias = program.addType(.ref(five), origin)
    let aliasOfAlias = program.addType(.ref(alias), origin)
    let zero = program.addType(.floats(FloatSet(-0.0)), origin)
    let text = program.addType(.text(0), origin)
    let bytes = program.addType(.bytes(1), origin)
    let null = program.addType(.simple(SimpleSet(22...22)), origin)
    let range = program.addType(.integers(IntegerSet(Int65(1), Int65(2), exclusive: false)), origin)
    let uint = program.addType(.majors(1), origin)
    let half = program.addType(.floats(FloatSet(width: .half)), origin)

    #expect(program.literal(aliasOfAlias) == .integer(Int65(5)))
    #expect(program.resolved(aliasOfAlias) == .integers(IntegerSet(Int65(5))))
    #expect(program.literal(zero) == ScalarKey(binary64: 0))
    #expect(program.literal(text) == .text(Array("kid".utf8)))
    #expect(program.literal(bytes) == .bytes([1, 2]))
    #expect(program.literal(null) == .simple(22))
    #expect(program.literal(range) == nil)
    #expect(program.literal(uint) == nil)
    #expect(program.literal(half) == nil)

    let list = program.addList([five, text, bytes])
    #expect(Array(program.list(list)) == [five, text, bytes])
    #expect(program.list(program.addList([])).isEmpty)
  }

  @Test func aCycleOfReferencesEnds() {
    var program = Program()
    let origin = Origin(span: -1, rule: 0)
    let a = program.addType(.ref(1), origin)
    _ = program.addType(.ref(a), origin)
    #expect(program.literal(a) == nil)
    guard case .ref = program.resolved(a) else {
      Issue.record("A cycle resolved to \(program.resolved(a))")
      return
    }
  }

  @Test func controlsAreNamedAsInTheSchema() {
    let names = ["size", "bits", "cbor", "cborseq", "and", "within", "lt", "le", "gt", "ge", "eq", "ne", "default"]
    #expect(names.compactMap(Control.Operator.init(rawValue:)).map(\.rawValue) == names)
    #expect(Control.Operator(rawValue: "regexp") == nil)
  }
}
