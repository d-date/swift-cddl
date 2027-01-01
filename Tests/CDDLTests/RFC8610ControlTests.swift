import CBOR
import Foundation
import Testing

@testable import CDDL

/// RFC 8610 §3.8 as design §6.9 has it in 0.1: every control but `.regexp`, at its boundaries.
@Suite struct RFC8610ControlTests {
  static func control(_ op: Control.Operator, _ target: @escaping IRSchema, _ controller: @escaping IRSchema) -> IRSchema {
    { b in
      let target = target(&b)
      return b.control(op, target, controller(&b))
    }
  }

  static func bytes(_ bytes: UInt8...) -> CBORValue { .bytes(Data(bytes)) }

  // MARK: .size (§3.8.1)

  static let sizes: [(IRSchema, CBORValue, Bool)] = [
    /// §3.8.1: the number of bytes of a byte string.
    (control(.size, { $0.bstr() }, { $0.integer(4) }), bytes(1, 2, 3, 4), true),
    /// One byte short.
    (control(.size, { $0.bstr() }, { $0.integer(4) }), bytes(1, 2, 3), false),
    /// Figure 8: `bstr .size (1..63)` holds no empty string.
    (control(.size, { $0.bstr() }, { $0.range(1, 63) }), bytes(), false),
    /// The upper end of the range.
    (control(.size, { $0.bstr() }, { $0.range(1, 63) }), .bytes(Data(count: 63)), true),
    /// Past it.
    (control(.size, { $0.bstr() }, { $0.range(1, 63) }), .bytes(Data(count: 64)), false),
    /// Text counts UTF-8 bytes: "é" is 2.
    (control(.size, { $0.tstr() }, { $0.integer(2) }), "\u{E9}", true),
    /// Three bytes of text are not 2.
    (control(.size, { $0.tstr() }, { $0.integer(2) }), "abc", false),
    /// `uint .size 1` is 0...256 (Figure 9), so 255.
    (control(.size, { $0.uint() }, { $0.integer(1) }), 255, true),
    /// 256 needs two bytes.
    (control(.size, { $0.uint() }, { $0.integer(1) }), 256, false),
    /// Figure 9: `uint .size 3` holds 16777215.
    (control(.size, { $0.uint() }, { $0.integer(3) }), 16_777_215, true),
    /// ... but not 16777216, which its comment's `...` excludes.
    (control(.size, { $0.uint() }, { $0.integer(3) }), 16_777_216, false),
    /// `uint .size 0` is 0...1.
    (control(.size, { $0.uint() }, { $0.integer(0) }), 0, true),
    /// 1 needs a byte.
    (control(.size, { $0.uint() }, { $0.integer(0) }), 1, false),
    /// Design §6.9: N of 8 holds every uint.
    (control(.size, { $0.uint() }, { $0.integer(8) }), .unsigned(.max), true),
    /// N above 8 too, without computing 256^N.
    (control(.size, { $0.uint() }, { $0.integer(100) }), .unsigned(.max), true),
    /// 2^56 needs 8 bytes.
    (control(.size, { $0.uint() }, { $0.integer(7) }), .unsigned(1 << 56), false),
    /// A range of sizes: 65535 fits 2 bytes.
    (control(.size, { $0.uint() }, { $0.range(1, 2) }), 65_535, true),
    /// 65536 does not.
    (control(.size, { $0.uint() }, { $0.range(1, 2) }), 65_536, false),
    /// DT-30: a negative integer has no size.
    (control(.size, { $0.int() }, { $0.integer(1) }), -1, false),
    /// Nor has an array.
    (control(.size, { $0.any() }, { $0.integer(1) }), [1], false),
    /// The target is matched first.
    (control(.size, { $0.bstr() }, { $0.integer(1) }), "a", false),
  ]

  @Test(arguments: sizes)
  func sizeCountsBytes(schema: IRSchema, value: CBORValue, expected: Bool) {
    #expect(MachineTests.verdict(schema, value) == expected)
  }

  // MARK: .bits (§3.8.2)

  /// Figure 10's `flags`: 8…15, 0, and 4…7.
  static let flags: IRSchema = { b in b.type(.integers(IntegerSet(unionOf: [IntegerSet(Int65(0)), IntegerSet(Int65(4), Int65(15), exclusive: false)]))) }

  static let bits: [(IRSchema, CBORValue, Bool)] = [
    /// Figure 10: one of the ten examples of `tcpflagbytes`.
    (control(.bits, { $0.bstr() }, flags), bytes(0x90, 0x6D), true),
    /// Another.
    (control(.bits, { $0.bstr() }, flags), bytes(0x01, 0xFC), true),
    /// Bit 1 is not a flag.
    (control(.bits, { $0.bstr() }, flags), bytes(0x02), false),
    /// §3.8.2: an all-clear instance may be empty...
    (control(.bits, { $0.bstr() }, flags), bytes(), true),
    /// ... or any number of zero bytes.
    (control(.bits, { $0.bstr() }, flags), bytes(0, 0, 0), true),
    /// Bit 64 is the lowest bit of the ninth byte.
    (control(.bits, { $0.bstr() }, { $0.range(0, 63) }), bytes(0, 0, 0, 0, 0, 0, 0, 0, 1), false),
    /// ... which `0..64` allows.
    (control(.bits, { $0.bstr() }, { $0.range(0, 64) }), bytes(0, 0, 0, 0, 0, 0, 0, 0, 1), true),
    /// Figure 10's `rwxbits = uint .bits rwx`: 7 sets bits 0, 1 and 2.
    (control(.bits, { $0.uint() }, { $0.range(0, 2) }), 7, true),
    /// 8 sets bit 3.
    (control(.bits, { $0.uint() }, { $0.range(0, 2) }), 8, false),
    /// 0 sets no bit.
    (control(.bits, { $0.uint() }, { $0.integer(5) }), 0, true),
    /// Bit 63 of an unsigned integer.
    (control(.bits, { $0.uint() }, { $0.integer(63) }), .unsigned(1 << 63), true),
    /// Bits 0 and 63, of which the controller allows one.
    (control(.bits, { $0.uint() }, { $0.integer(63) }), .unsigned(1 << 63 | 1), false),
    /// DT-31: a negative integer has no bits.
    (control(.bits, { $0.int() }, { $0.integer(0) }), -1, false),
    /// Nor has text.
    (control(.bits, { $0.any() }, { $0.integer(0) }), "a", false),
  ]

  @Test(arguments: bits)
  func bitsAllowsOnlyTheNumberedBits(schema: IRSchema, value: CBORValue, expected: Bool) {
    #expect(MachineTests.verdict(schema, value) == expected)
  }

  // MARK: .cbor and .cborseq (§3.8.4)

  static let payloads: [(IRSchema, CBORValue, Bool)] = [
    /// §3.8.4: the byte string carries one data item that matches the controller.
    (control(.cbor, { $0.bstr() }, { $0.int() }), bytes(0x01), true),
    /// A data item that does not match.
    (control(.cbor, { $0.bstr() }, { $0.int() }), bytes(0x61, 0x61), false),
    /// Design §7: no bytes are no data item.
    (control(.cbor, { $0.bstr() }, { $0.any() }), bytes(), false),
    /// Trailing bytes: two items.
    (control(.cbor, { $0.bstr() }, { $0.any() }), bytes(0x00, 0x00), false),
    /// DT-22: a duplicate key inside a payload does not match.
    (control(.cbor, { $0.bstr() }, { $0.any() }), bytes(0xA2, 0x01, 0x00, 0x01, 0x00), false),
    /// Invalid UTF-8 inside a payload does not match.
    (control(.cbor, { $0.bstr() }, { $0.any() }), bytes(0x62, 0xC3, 0x28), false),
    /// A container payload.
    (control(.cbor, { $0.bstr() }, { b in b.array(b.entry(b.int())) }), bytes(0x81, 0x01), true),
    /// Text is not a byte string, whatever the target.
    (control(.cbor, { $0.any() }, { $0.any() }), "\u{1}", false),
    /// DT-34: the empty sequence is `[]`.
    (control(.cborseq, { $0.bstr() }, { b in b.array(b.entry(0, -1, b.int())) }), bytes(), true),
    /// Two items back to back.
    (control(.cborseq, { $0.bstr() }, { b in b.array(b.entry(0, -1, b.int())) }), bytes(0x01, 0x02), true),
    /// An item that does not match the array's entry.
    (control(.cborseq, { $0.bstr() }, { b in b.array(b.entry(0, -1, b.int())) }), bytes(0x01, 0x61, 0x61), false),
    /// Items of different types in order.
    (control(.cborseq, { $0.bstr() }, { b in b.array(b.sequence(b.entry(b.int()), b.entry(b.tstr()))) }), bytes(0x01, 0x61, 0x61), true),
    /// A break byte is no item, even though the wrapping ends in one.
    (control(.cborseq, { $0.bstr() }, { $0.any() }), bytes(0xFF), false),
    /// An item cut short.
    (control(.cborseq, { $0.bstr() }, { $0.any() }), bytes(0x82, 0x01), false),
    /// The wrapping closes only what it opened: an indefinite array left open is cut short.
    (control(.cborseq, { $0.bstr() }, { $0.any() }), bytes(0x9F, 0x01), false),
    /// A sequence of one indefinite-length array.
    (control(.cborseq, { $0.bstr() }, { b in b.array(b.entry(b.array(b.entry(b.int())))) }), bytes(0x9F, 0x01, 0xFF), true),
  ]

  @Test(arguments: payloads)
  func payloadsDecodeAndMatch(schema: IRSchema, value: CBORValue, expected: Bool) {
    #expect(MachineTests.verdict(schema, value) == expected)
  }

  /// Design §6.1: a payload is decoded once per byte string, however many alternatives decode it:
  /// `bstr .cbor [1] / bstr .cbor [int]` on `h'8101'` spends its 2 bytes once.
  @Test func payloadsDecodeOnce() throws {
    var build = IRBuilder()
    let one = build.control(.cbor, build.bstr(), build.array(build.entry(build.integer(2))))
    let any = build.control(.cbor, build.bstr(), build.array(build.entry(build.int())))
    let root = build.choice(one, any)
    let run = try build.run(Self.bytes(0x81, 0x01), root, options: CDDLValidationOptions(maxDecodedBytes: 2))
    #expect(run.matched)
    #expect(run.machine.budget.decodedBytes == 0)
    // The byte string, then the payload's array and element: no second copy.
    #expect(run.machine.arena.kind.count == 3)
    #expect(throws: CDDLValidationError.limitExceeded(.decodedBytes)) {
      try build.run(Self.bytes(0x81, 0x01), root, options: CDDLValidationOptions(maxDecodedBytes: 1))
    }
  }

  /// Design §6.9, §7: a payload deeper than maxDepth gives no verdict, for `.cbor` and for each item of `.cborseq`.
  @Test(arguments: [Control.Operator.cbor, .cborseq])
  func deepPayloadsReachTheDepthLimit(op: Control.Operator) throws {
    var build = IRBuilder()
    let root = build.control(op, build.bstr(), build.any())
    // [[[]]] is 3 deep.
    let payload = Self.bytes(0x81, 0x81, 0x80)
    #expect(try build.run(payload, root, options: CDDLValidationOptions(maxDepth: 3)).matched)
    #expect(throws: CDDLValidationError.limitExceeded(.depth)) {
      try build.run(payload, root, options: CDDLValidationOptions(maxDepth: 2))
    }
  }

  /// Design §6.1: synthetic scalars are interned by value, so two strings of one length share one length item.
  @Test func syntheticLengthsAreInterned() throws {
    var build = IRBuilder()
    let root = build.array(build.entry(0, -1, build.control(.size, build.bstr(), build.integer(2))))
    let run = try build.run([Self.bytes(1, 2), Self.bytes(3, 4)], root)
    #expect(run.matched)
    #expect(run.machine.arena.kind.count == 4)
  }

  // MARK: .and and .within (§3.8.5)

  static let intersections: [(IRSchema, CBORValue, Bool)] = [
    /// §3.8.5: both sides must match.
    (control(.and, { $0.uint() }, { $0.range(0, 5) }), 3, true),
    /// The controller does not hold 6.
    (control(.and, { $0.uint() }, { $0.range(0, 5) }), 6, false),
    /// The target does not hold -1.
    (control(.and, { $0.uint() }, { $0.range(-5, 5) }), -1, false),
    /// DT-35: `.within` is `.and` without a static check.
    (control(.within, { $0.int() }, { $0.uint() }), 1, true),
    /// -1 is an int but not a uint.
    (control(.within, { $0.int() }, { $0.uint() }), -1, false),
  ]

  @Test(arguments: intersections)
  func andAndWithinMatchBothSides(schema: IRSchema, value: CBORValue, expected: Bool) {
    #expect(MachineTests.verdict(schema, value) == expected)
  }

  // MARK: .lt .le .gt .ge .eq .ne .default (§3.8.6)

  static let comparisons: [(IRSchema, CBORValue, Bool)] = [
    /// §3.8.6: `.lt` is less than.
    (control(.lt, { $0.int() }, { $0.integer(10) }), 9, true),
    /// Not equal.
    (control(.lt, { $0.int() }, { $0.integer(10) }), 10, false),
    /// `.le` includes equal.
    (control(.le, { $0.int() }, { $0.integer(10) }), 10, true),
    /// Not greater.
    (control(.le, { $0.int() }, { $0.integer(10) }), 11, false),
    /// `.gt` is greater than.
    (control(.gt, { $0.int() }, { $0.integer(10) }), 11, true),
    /// Not equal.
    (control(.gt, { $0.int() }, { $0.integer(10) }), 10, false),
    /// `.ge` includes equal.
    (control(.ge, { $0.int() }, { $0.integer(10) }), 10, true),
    /// Not less.
    (control(.ge, { $0.int() }, { $0.integer(10) }), 9, false),
    /// Major type 1 compares as the integer it is: -1 is not above -1.
    (control(.gt, { $0.int() }, { $0.integer(-1) }), -1, false),
    /// 0 is above -1.
    (control(.gt, { $0.int() }, { $0.integer(-1) }), 0, true),
    /// -2^64 is below -2^63.
    (control(.lt, { $0.int() }, { $0.integer(Int64.min) }), .negative(.max), true),
    /// 2^64 - 1 is at most itself.
    (control(.le, { $0.uint() }, { $0.type(.integers(IntegerSet(.max))) }), .unsigned(.max), true),
    /// Floats against a float constant.
    (control(.gt, { $0.float() }, { $0.number(0.5) }), .double(0.5), false),
    /// The next double up.
    (control(.gt, { $0.float() }, { $0.number(0.5) }), .double((0.5).nextUp), true),
    /// A float against an integer constant, exactly: `number .ge 0` (§3.8.6's `speed`).
    (control(.ge, { $0.float() }, { $0.integer(0) }), .double(-0.0), true),
    /// A float just below an integer.
    (control(.lt, { $0.float() }, { $0.integer(1) }), .double((1.0).nextDown), true),
    /// Design §6.9: no rounding. 2^53 + 1 is above the double 2^53, though it rounds to it.
    (control(.le, { $0.int() }, { $0.number(9_007_199_254_740_992) }), 9_007_199_254_740_993, false),
    /// 2^53 itself.
    (control(.le, { $0.int() }, { $0.number(9_007_199_254_740_992) }), 9_007_199_254_740_992, true),
    /// -0.0 is not below 0.0.
    (control(.lt, { $0.float() }, { $0.number(0) }), .double(-0.0), false),
    /// Design §6.9: NaN does not compare.
    (control(.ge, { $0.float() }, { $0.integer(0) }), .double(.nan), false),
    /// Nor the other way.
    (control(.lt, { $0.float() }, { $0.number(1) }), .double(.nan), false),
    /// Text is no number.
    (control(.lt, { $0.any() }, { $0.integer(1) }), "a", false),
    /// 0.1: a bignum is a tag, not a number (design §6.11.1).
    (control(.lt, { $0.any() }, { $0.integer(1) }), .tagged(2, .bytes(Data())), false),
    /// `.eq` with an integer constant.
    (control(.eq, { $0.int() }, { $0.integer(1) }), 1, true),
    /// Another integer.
    (control(.eq, { $0.int() }, { $0.integer(1) }), 2, false),
    /// Design §6.9 [eq-intfloat]: numbers compare by value at the top level, so `int .eq 1.0` takes 1.
    (control(.eq, { $0.int() }, { $0.number(1) }), 1, true),
    /// And `float .eq 1` takes 1.0.
    (control(.eq, { $0.float() }, { $0.integer(1) }), .double(1), true),
    /// -0.0 equals 0.0, so `.ne` excludes it.
    (control(.ne, { $0.float() }, { $0.number(0) }), .double(-0.0), false),
    /// NaN equals no constant.
    (control(.eq, { $0.float() }, { $0.number(1.5) }), .double(.nan), false),
    /// So `.ne` takes it.
    (control(.ne, { $0.float() }, { $0.number(1.5) }), .double(.nan), true),
    /// §3.8.6: text strings are equal when bytewise identical.
    (control(.eq, { $0.any() }, { $0.text("a") }), "a", true),
    /// Text is never equal to a byte string.
    (control(.eq, { $0.any() }, { $0.text("a") }), bytes(0x61), false),
    /// `.ne` excludes the equal text.
    (control(.ne, { $0.any() }, { $0.text("a") }), "a", false),
    /// And takes other text.
    (control(.ne, { $0.any() }, { $0.text("a") }), "b", true),
    /// And anything of another type.
    (control(.ne, { $0.any() }, { $0.text("a") }), 1, true),
    /// Byte strings by their bytes.
    (control(.eq, { $0.any() }, { $0.bytes([1]) }), bytes(1), true),
    /// Simple values by value: `true`.
    (control(.eq, { $0.any() }, { $0.type(.simple(SimpleSet(21...21))) }), true, true),
    /// `false` is not `true`.
    (control(.eq, { $0.any() }, { $0.type(.simple(SimpleSet(21...21))) }), false, false),
    /// Design §6.9 [ne-type]: a controller that is no single scalar is membership: `.eq` as `.and`.
    (control(.eq, { $0.int() }, { $0.range(1, 3) }), 2, true),
    /// Outside the controller.
    (control(.eq, { $0.int() }, { $0.range(1, 3) }), 4, false),
    /// `.ne` as the target without the controller.
    (control(.ne, { $0.int() }, { $0.range(1, 3) }), 2, false),
    /// Outside the controller.
    (control(.ne, { $0.int() }, { $0.range(1, 3) }), 4, true),
    /// `int .ne uint` takes the negative integers.
    (control(.ne, { $0.int() }, { $0.uint() }), -1, true),
    /// Q5, §3.8.6's `timer`: `.default` validates as `.ne`, so the default value is not sent.
    (control(.default, { $0.uint() }, { $0.integer(1) }), 1, false),
    /// Any other value is.
    (control(.default, { $0.uint() }, { $0.integer(1) }), 2, true),
    /// A controller that is no single scalar, as for `.ne`.
    (control(.default, { $0.int() }, { $0.range(1, 3) }), 3, false),
    /// The target is matched first, for every control.
    (control(.ne, { $0.uint() }, { $0.integer(1) }), -5, false),
  ]

  @Test(arguments: comparisons)
  func comparisonsAreExact(schema: IRSchema, value: CBORValue, expected: Bool) {
    #expect(MachineTests.verdict(schema, value) == expected)
  }

  // MARK: Steps (design §6.13)

  /// Design §6.9: finding the set bits of a byte string costs a step for each 64 bytes, and each set bit a match of
  /// the controller.
  @Test func bitsPayForTheScanAndEachSetBit() throws {
    var build = IRBuilder()
    let root = build.control(.bits, build.bstr(), build.any())
    let zeros = try build.run(.bytes(Data(count: 640)), root).steps
    var data = Data(count: 640)
    data[639] = 0xFF
    let eight = try build.run(.bytes(data), root).steps
    // 1 item, the control, the target, the control again, and 10 steps of scan.
    #expect(zeros == 14)
    // Each set bit adds an interned item, the controller and the control.
    #expect(eight == zeros + 8 * 3)
  }

  /// Design §6.13 point 6: bit numbers depend neither on `Int32` nor on the width of `Int`. A string of 2^28 + 1
  /// bytes has bits 2^31 - 1 and 2^31 on either side of the last byte boundary.
  @Test func bitNumbersPassInt32() throws {
    var build = IRBuilder()
    let root = build.control(.bits, build.bstr(), build.range(1 << 31 - 1, 1 << 31))
    var data = Data(count: 1 << 28 + 1)
    data[1 << 28 - 1] = 0x80
    data[1 << 28] = 0x01
    let run = try build.run(.bytes(data), root, options: CDDLValidationOptions(maxSteps: 10_000_000))
    #expect(run.matched)
    // 1 item, the control, the target, the control again, the scan, and 3 steps for each set bit.
    #expect(run.steps == 4 + (1 << 28 + 1 + 63) / 64 + 2 * 3)
  }
}
