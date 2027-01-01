import CBOR
import Foundation
import Testing

@testable import CDDL

/// 10^6 arrays nested around `0`. A global built once and never freed: freeing it recurses once per level in
/// swift-cbor, which overflows the stack of a test thread long before that (design §10.1).
let deeplyNested: CBORValue = {
  var value: CBORValue = 0
  for _ in 0..<1_000_000 {
    value = [value]
  }
  return value
}()

/// Design §6.1 and §6.13: the instance arena, its keys and the limits flattening and decoding spend.
@Suite struct ArenaTests {
  static func flatten(_ value: CBORValue, options: CDDLValidationOptions = CDDLValidationOptions()) throws(CDDLValidationError) -> Arena {
    var arena = Arena()
    var budget = Budget(options)
    _ = try arena.append(value, parent: -1, budget: &budget)
    return arena
  }

  static func raw(_ bytes: [UInt8]) -> CBORValue {
    .raw(try! CBORRawItem(Data(bytes), options: CBORDecodingOptions(maxDepth: 100)))
  }

  // MARK: Flattening

  static let kinds: [(CBORValue, [ItemKind])] = [
    /// RFC 8949 §3.1, major type 0.
    (.unsigned(.max), [.uint(.max)]),
    /// Major type 1: -2^64.
    (.negative(.max), [.nint(.max)]),
    /// Major type 2.
    (.bytes(Data([1, 2])), [.bytes]),
    /// Major type 3.
    ("a", [.text]),
    /// Major type 4: the array, then its elements in order.
    ([1, "a"], [.array, .uint(1), .text]),
    /// Major type 5: key, value, key, value, in wire order.
    (["k": 1, 2: -1], [.map, .text, .uint(1), .uint(2), .nint(0)]),
    /// Major type 6.
    (.tagged(1, 0), [.tag(1), .uint(0)]),
    /// RFC 8949 §3.4.3, design §6.1: tags 2 and 3 over a byte string are bignums, with the bytes as their child.
    (.tagged(2, .bytes(Data([1, 0]))), [.bignum(negative: false), .bytes]),
    /// Tag 3 over a byte string is a negative bignum, an empty magnitude included.
    (.tagged(3, .bytes(Data())), [.bignum(negative: true), .bytes]),
    /// Tag 2 over anything else is a plain tag.
    (.tagged(2, "x"), [.tag(2), .text]),
    /// Any other tag over a byte string is a plain tag.
    (.tagged(4, .bytes(Data())), [.tag(4), .bytes]),
    /// RFC 8949 §3.3: a simple value below 20.
    (.simple(16), [.simple(16)]),
    /// The greatest simple value.
    (.simple(255), [.simple(255)]),
    /// `false` is simple value 20.
    (false, [.simple(20)]),
    /// `true` is 21.
    (true, [.simple(21)]),
    /// `null` is 22.
    (.null, [.simple(22)]),
    /// `undefined` is 23.
    (.undefined, [.simple(23)]),
    /// A binary32 float as binary64 bits.
    (.float(1.5), [.float((1.5).bitPattern)]),
    /// The sign of zero is kept.
    (.double(-0.0), [.float(0x8000_0000_0000_0000)]),
    /// A binary32 NaN's payload is kept, moved to where binary64 holds it.
    (.float(Float(bitPattern: 0x7FA0_0001)), [.float(0x7FF4_0000_2000_0000)]),
    /// A `.raw` item is the item its bytes decode to.
    (raw([0x82, 0x01, 0x61, 0x61]), [.array, .uint(1), .text]),
    /// Design §6.1: a tag 2 over a `.raw` byte string is a bignum, as over the byte string it decodes to.
    (.tagged(2, raw([0x41, 0x05])), [.bignum(negative: false), .bytes]),
    /// A tag 3 over a `.raw` byte string is a negative bignum.
    (.tagged(3, raw([0x40])), [.bignum(negative: true), .bytes]),
    /// A tag 2 over a `.raw` item that is not a byte string stays a plain tag.
    (.tagged(2, raw([0x01])), [.tag(2), .uint(1)]),
    /// Nested containers in pre-order.
    ([[0: [.tagged(24, .bytes(Data()))]], 1], [.array, .map, .uint(0), .array, .tag(24), .bytes, .uint(1)]),
  ]

  @Test(arguments: kinds)
  func everyCaseFlattens(value: CBORValue, kinds: [ItemKind]) throws {
    let arena = try Self.flatten(value)
    #expect(arena.kind == kinds)
    #expect(arena.parent.count == kinds.count)
    #expect(arena.children.count == kinds.count)
    #expect(arena.height.count == kinds.count)
    #expect(arena.value.count == kinds.count)
    #expect(arena.links.count == kinds.count - 1)
  }

  static let heights: [(CBORValue, [Int32])] = [
    /// Design §6.4.3: a scalar is 1.
    (0, [1]),
    /// An empty container is 1.
    ([], [1]),
    /// A map key decoded from a `.raw` item has the height of what it decodes to: `{[[[1]]]: 0}`.
    (raw([0xA1, 0x81, 0x81, 0x81, 0x01, 0x00]), [5, 4, 3, 2, 1, 1]),
    /// A `.raw` element counts toward its container's height.
    ([raw([0x81, 0x80])], [3, 2, 1]),
    /// A tag is one above its content, a `.raw` one included.
    (.tagged(24, raw([0x81, 0x01])), [3, 2, 1]),
  ]

  @Test(arguments: heights)
  func heightsCountTheLevelsBelow(value: CBORValue, heights: [Int32]) throws {
    #expect(try Self.flatten(value).height == heights)
  }

  @Test func itemsLinkToTheirParentsAndChildren() throws {
    var arena = Arena()
    var budget = Budget(CDDLValidationOptions())
    let value: CBORValue = [1, ["k": .tagged(24, .bytes(Data([0x05])))], [[]]]
    let root = try arena.append(value, parent: -1, budget: &budget)
    // 0 [ 1 1, 2 { 3 "k": 4 24(5 h'05') }, 6 [ 7 [] ] ]
    #expect(root == 0)
    #expect(arena.parent == [-1, 0, 0, 2, 2, 4, 0, 6])
    #expect(arena.height == [4, 1, 3, 1, 2, 1, 2, 1])
    #expect(arena.arrayCount(0) == 3)
    #expect((0..<3).map { arena.element(0, $0) } == [1, 2, 6])
    #expect(arena.memberCount(2) == 1)
    #expect(arena.member(2, 0) == (key: 3, value: 4))
    #expect(arena.tag(4)! == (number: 24, content: 5))
    #expect(arena.arrayCount(7) == 0)
    #expect(arena.arrayCount(2) == nil)
    #expect(arena.memberCount(0) == nil)
    #expect(arena.tag(1) == nil)

    #expect(arena.path(to: 0) == CDDLPath(components: []))
    #expect(arena.path(to: 3) == CDDLPath(components: [.index(1), .memberKey("k")]))
    #expect(arena.path(to: 5) == CDDLPath(components: [.index(1), .member("k"), .tagContent(24)]))
    #expect(arena.path(to: 7) == CDDLPath(components: [.index(2), .index(0)]))

    // A payload decoded from item 5 is a tree of its own under it.
    let payload = try arena.append([1], parent: 5, budget: &budget)
    #expect(payload == 8)
    #expect(arena.parent[8...] == [5, 8])
    #expect(arena.height[5] == 1)
    #expect(arena.height[8] == 2)
    #expect(arena.path(to: 9) == CDDLPath(components: [.index(1), .member("k"), .tagContent(24), .decoded, .index(0)]))
  }

  @Test func bignumsReadAsTags() throws {
    let arena = try Self.flatten([.tagged(3, .bytes(Data([1]))), .tagged(2, .bytes(Data()))])
    #expect(arena.tag(1)! == (number: 3, content: 2))
    #expect(arena.tag(3)! == (number: 2, content: 4))
    #expect(arena.path(to: 2) == CDDLPath(components: [.index(0), .tagContent(3)]))
  }

  /// Design §10.1: 10^6 levels flatten without recursion, at one step per item.
  @Test func aMillionLevelsFlatten() throws {
    let items = 1_000_001
    let arena = try Self.flatten(deeplyNested, options: CDDLValidationOptions(maxSteps: items))
    #expect(arena.kind.count == items)
    #expect(arena.height[0] == Int32(items))
    #expect(arena.kind[items - 1] == .uint(0))
    #expect(arena.parent[items - 1] == Int32(items - 2))
    #expect(throws: CDDLValidationError.limitExceeded(.steps)) {
      try Self.flatten(deeplyNested, options: CDDLValidationOptions(maxSteps: items - 1))
    }
  }

  // MARK: Limits (design §6.13)

  static let stepCounts: [(CBORValue, Int)] = [
    /// One step per item (design §6.1): a scalar.
    (0, 1),
    /// An empty container is one item.
    ([], 1),
    /// Nested containers: every element, key and value is an item.
    ([1, [2, 3], ["a": 4]], 8),
    /// A bignum is a tag and its byte string.
    (.tagged(2, .bytes(Data([1]))), 2),
    /// A `.raw` item costs the items it decodes to.
    (raw([0x82, 0x01, 0x02]), 3),
    /// A bignum over a `.raw` byte string costs the same as over the byte string.
    (.tagged(2, raw([0x41, 0x05])), 2),
  ]

  @Test(arguments: stepCounts)
  func flatteningTakesExactlyOneStepPerItem(value: CBORValue, steps: Int) throws {
    var arena = Arena()
    var budget = Budget(CDDLValidationOptions(maxSteps: steps))
    _ = try arena.append(value, parent: -1, budget: &budget)
    #expect(budget.steps == 0)
    #expect(throws: CDDLValidationError.limitExceeded(.steps)) {
      try Self.flatten(value, options: CDDLValidationOptions(maxSteps: steps - 1))
    }
  }

  @Test func chargingStopsAtTheBoundAndSpendsNothingPast() throws {
    var budget = Budget(CDDLValidationOptions(maxSteps: 3))
    try budget.charge(2)
    #expect(throws: CDDLValidationError.limitExceeded(.steps)) { try budget.charge(2) }
    #expect(budget.steps == 1)
    try budget.charge(1)
    try budget.charge(0)
    #expect(budget.steps == 0)
  }

  static let depths: [(CBORValue, Int)] = [
    /// Design §6.1: a `.raw` item decodes under maxDepth, counting itself as 1 as swift-cbor does.
    (raw([0x81, 0x81, 0x80]), 3),
    /// A map's value is a level below the map.
    (raw([0xA1, 0x01, 0x81, 0x00]), 3),
    /// The depth counts from the raw item, not from the top-level value.
    ([[raw([0x81, 0x80])]], 2),
  ]

  @Test(arguments: depths)
  func rawItemsDecodeUnderMaxDepth(value: CBORValue, depth: Int) throws {
    _ = try Self.flatten(value, options: CDDLValidationOptions(maxDepth: depth))
    #expect(throws: CDDLValidationError.limitExceeded(.depth)) {
      try Self.flatten(value, options: CDDLValidationOptions(maxDepth: depth - 1))
    }
  }

  @Test func rawItemsCountAgainstMaxDecodedBytes() throws {
    var arena = Arena()
    var budget = Budget(CDDLValidationOptions(maxDecodedBytes: 3))
    _ = try arena.append(Self.raw([0x82, 0x01, 0x02]), parent: -1, budget: &budget)
    #expect(budget.decodedBytes == 0)
    #expect(throws: CDDLValidationError.limitExceeded(.decodedBytes)) {
      try Self.flatten(Self.raw([0x82, 0x01, 0x02]), options: CDDLValidationOptions(maxDecodedBytes: 2))
    }
    // The bytes of every raw item add up.
    let two = Self.raw([0x81, 0x01])
    _ = try Self.flatten([two, two], options: CDDLValidationOptions(maxDecodedBytes: 4))
    #expect(throws: CDDLValidationError.limitExceeded(.decodedBytes)) {
      try Self.flatten([two, two], options: CDDLValidationOptions(maxDecodedBytes: 3))
    }
  }

  @Test func payloadFailuresAreReturnedNotThrown() throws {
    var budget = Budget(CDDLValidationOptions(maxDecodedBytes: 5))
    let trailing = try budget.decode(Data([0x01, 0x02]))
    let decoded = try budget.decode(Data([0x18, 0x18]))
    #expect(trailing == .failure(.trailingBytes))
    #expect(decoded == .success(24))
    #expect(budget.decodedBytes == 1)
    #expect(throws: CDDLValidationError.limitExceeded(.decodedBytes)) { try budget.decode(Data([0x00, 0x00])) }
  }

  // MARK: Synthetic items

  @Test func syntheticScalarsAreInternedByValue() throws {
    var arena = Arena()
    var budget = Budget(CDDLValidationOptions(maxSteps: 4))
    let string = try arena.append(.bytes(Data(count: 3)), parent: -1, budget: &budget)
    let length = try arena.intern(3, from: string, budget: &budget)
    let again = try arena.intern(3, from: 0, budget: &budget)
    let one = try arena.intern(.float(1), from: string, budget: &budget)
    let double = try arena.intern(.double(1), from: string, budget: &budget)
    #expect(again == length)
    #expect(double == one)
    #expect(budget.steps == 1)
    #expect(arena.kind[Int(length)] == .uint(3))
    #expect(arena.parent[Int(length)] == string)
    #expect(arena.path(to: length) == CDDLPath(components: [.decoded]))
  }

  // MARK: Scalar keys (RFC 8949 §5.6.1)

  static let keys: [(CBORValue, CBORValue, Bool)] = [
    /// RFC 8949 §5.6.1: floats compare by value, whatever their width.
    (.float(1), .double(1), true),
    /// 0.0 and -0.0 are one value.
    (.double(0.0), .double(-0.0), true),
    /// Erratum 8589: NaNs are equal when their sign and payload are.
    (.double(.nan), .float(.nan), true),
    /// NaNs of opposite signs differ.
    (.double(.nan), .double(-.nan), false),
    /// NaNs of different payloads differ.
    (.double(Double(bitPattern: 0x7FF8_0000_0000_0001)), .double(.nan), false),
    /// Integers stay apart from floats.
    (1, .double(1), false),
    /// 0 of major type 0 is not -1 of major type 1.
    (.unsigned(0), .negative(0), false),
    /// -2^64 equals itself.
    (.negative(.max), .negative(.max), true),
    /// Text compares by UTF-8 bytes, not by canonical equivalence.
    ("\u{E9}", "e\u{301}", false),
    /// Text is not a byte string with the same bytes.
    ("a", .bytes(Data("a".utf8)), false),
    /// Byte strings compare by their bytes.
    (.bytes(Data([1])), .bytes(Data([1])), true),
    /// `null` and `undefined` are different simple values.
    (.null, .undefined, false),
    /// `false` however it is built.
    (false, .bool(false), true),
    /// An unassigned simple value equals itself.
    (.simple(19), .simple(19), true),
  ]

  @Test(arguments: keys)
  func scalarKeysCompareAsTheDataModelDoes(a: CBORValue, b: CBORValue, equal: Bool) throws {
    let left = try #require(ScalarKey(a))
    let right = try #require(ScalarKey(b))
    #expect((left == right) == equal)
    #expect((a == b) == equal)
    if equal { #expect(left.hashValue == right.hashValue) }
  }

  @Test func onlyScalarsHaveKeys() throws {
    #expect(ScalarKey([1]) == nil)
    #expect(ScalarKey(["a": 1]) == nil)
    #expect(ScalarKey(.tagged(2, .bytes(Data([1])))) == nil)
    #expect(ScalarKey(Self.raw([0x01])) == nil)
    let arena = try Self.flatten([.tagged(2, .bytes(Data([1]))), "kid"])
    var budget = Budget(CDDLValidationOptions())
    #expect(try arena.scalarKey(1, budget: &budget) == nil)
    #expect(try arena.scalarKey(2, budget: &budget) == .bytes([1]))
    #expect(try arena.scalarKey(3, budget: &budget) == .text(Array("kid".utf8)))
  }

  static let keyCharges: [(CBORValue, Int32)] = [
    /// Design §6.13(1): the key of a number copies nothing.
    (.unsigned(.max), 0),
    /// The key of a string copies it: a step for each 64 bytes started.
    (.bytes(Data(count: 64)), 1),
    /// One byte past a chunk starts the next, for text as for bytes.
    (.text(String(repeating: "a", count: 65)), 2),
    /// A 1 MiB byte string.
    (.bytes(Data(count: 1 << 20)), 16_384),
  ]

  @Test(arguments: keyCharges)
  func stringKeysCostAStepPer64Bytes(value: CBORValue, steps: Int32) throws {
    var arena = try Self.flatten(value)
    var budget = Budget(CDDLValidationOptions(maxSteps: 3 * Int(steps) + 1))
    #expect(try arena.scalarKey(0, budget: &budget) == ScalarKey(value))
    // Interning pays for the key, found or not, and one step for a new item.
    let id = try arena.intern(value, from: 0, budget: &budget)
    #expect(try arena.intern(value, from: 0, budget: &budget) == id)
    #expect(budget.steps == 0)
    guard steps > 0 else { return }
    var short = Budget(CDDLValidationOptions(maxSteps: Int(steps) - 1))
    #expect(throws: CDDLValidationError.limitExceeded(.steps)) { try arena.scalarKey(0, budget: &short) }
  }

  // MARK: Value sets (design §6.11)

  static let program: Program = {
    var program = Program()
    program.strings = [Array("abc".utf8), [1, 2, 3], Array(repeating: 0x61, count: 128)]
    return program
  }()

  static let bignumFive: CBORValue = .tagged(2, .bytes(Data([0x05])))
  static let text255 = CBORValue.text(String(repeating: "a", count: 255))
  static let text256 = CBORValue.text(String(repeating: "a", count: 256))

  static let valueSets: [(TypeNode, CBORValue, Bool)] = [
    /// RFC 8610 §2.2.3: `#` matches anything.
    (.any, [1], true),
    /// Design §5.7: `.never` matches nothing.
    (.never, 0, false),
    /// `#0` is major type 0.
    (.majors(1), 0, true),
    /// `#0` is not major type 1.
    (.majors(1), -1, false),
    /// RFC 8610 Appendix D: a bignum is not a `uint`.
    (.majors(1), bignumFive, false),
    /// A bignum is a tag: `#6`.
    (.majors(1 << 6), bignumFive, true),
    /// `#7` holds floats.
    (.majors(1 << 7), .double(1), true),
    /// `#7` holds simple values.
    (.majors(1 << 7), .null, true),
    /// Design §6.11.3: `#0.24` is 0...255, so it matches 1.
    (.head(major: 0, ai: 24), 1, true),
    /// `#0.24` holds 255, the most one byte holds.
    (.head(major: 0, ai: 24), 255, true),
    /// `#0.24` does not hold 256, which needs two bytes.
    (.head(major: 0, ai: 24), 256, false),
    /// `#0.5` is {5}.
    (.head(major: 0, ai: 5), 5, true),
    /// `#0.5` does not hold 6.
    (.head(major: 0, ai: 5), 6, false),
    /// -6 has argument 5, but major type 1.
    (.head(major: 0, ai: 5), -6, false),
    /// `#0.27` holds 2^64 - 1.
    (.head(major: 0, ai: 27), .unsigned(.max), true),
    /// `#1.0` is {-1}.
    (.head(major: 1, ai: 0), -1, true),
    /// `#1.25` holds -65536, argument 65535.
    (.head(major: 1, ai: 25), -65_536, true),
    /// `#1.25` does not hold -65537, argument 65536.
    (.head(major: 1, ai: 25), -65_537, false),
    /// `#2.n` counts bytes.
    (.head(major: 2, ai: 1), .bytes(Data([1])), true),
    /// `#2.1` is not the empty byte string.
    (.head(major: 2, ai: 1), .bytes(Data()), false),
    /// `#2.1` is not one byte of text.
    (.head(major: 2, ai: 1), "a", false),
    /// `#3.24` is text of up to 255 bytes.
    (.head(major: 3, ai: 24), text255, true),
    /// 256 bytes of text need two bytes of length.
    (.head(major: 3, ai: 24), text256, false),
    /// `#3.n` counts UTF-8 bytes: é is 2.
    (.head(major: 3, ai: 2), "\u{E9}", true),
    /// `#4.n` counts elements.
    (.head(major: 4, ai: 2), [1, 2], true),
    /// `#4.2` does not hold one element.
    (.head(major: 4, ai: 2), [1], false),
    /// `#5.n` counts members, not keys and values.
    (.head(major: 5, ai: 1), [1: 2], true),
    /// `#5.0` is the empty map.
    (.head(major: 5, ai: 0), .map(CBORMap()), true),
    /// Design §6.11.1: an integer literal matches its value in major type 0 or 1.
    (.integers(IntegerSet(Int65(5))), 5, true),
    /// Q4: a bignum matches no literal, even with the same value.
    (.integers(IntegerSet(Int65(5))), bignumFive, false),
    /// Q4: nor with leading zeros.
    (.integers(IntegerSet(Int65(5))), .tagged(2, .bytes(Data([0x00, 0x05]))), false),
    /// Q4: in 0.1 a bignum beyond 2^64 - 1 matches no range either.
    (.integers(IntegerSet(Int65(0), .max, exclusive: false)), .tagged(2, .bytes(Data([1, 0, 0, 0, 0, 0, 0, 0, 0]))), false),
    /// -2^64, the least integer of major type 1.
    (.integers(IntegerSet(.min)), .negative(.max), true),
    /// 2^64 - 1, the greatest of major type 0.
    (.integers(IntegerSet(.max)), .unsigned(.max), true),
    /// The same argument in the other major type is another integer.
    (.integers(IntegerSet(.max)), .negative(.max), false),
    /// RFC 8610 §2.2.1: `5` does not include any float.
    (.integers(IntegerSet(Int65(5))), .double(5), false),
    /// `5.0` does not include any integer.
    (.floats(FloatSet(5)), 5, false),
    /// Design §6.11.2: floats by IEEE value, so `0.0` matches -0.0.
    (.floats(FloatSet(0.0)), .double(-0.0), true),
    /// `float16` is a value set: it holds 65504 sent as binary32.
    (.floats(FloatSet(width: .half)), .float(65_504), true),
    /// `float16` does not hold 65505.
    (.floats(FloatSet(width: .half)), .double(65_505), false),
    /// `float32` holds 65505 sent as binary64.
    (.floats(FloatSet(width: .single)), .double(65_505), true),
    /// A text literal matches the same bytes.
    (.text(0), "abc", true),
    /// One byte off.
    (.text(0), "abd", false),
    /// A prefix, of another length.
    (.text(0), "ab", false),
    /// A byte string with the same bytes is not text.
    (.text(0), .bytes(Data("abc".utf8)), false),
    /// A byte string literal matches the same bytes.
    (.bytes(1), .bytes(Data([1, 2, 3])), true),
    /// A prefix, of another length.
    (.bytes(1), .bytes(Data([1, 2])), false),
    /// An array of those numbers is not a byte string.
    (.bytes(1), [1, 2, 3], false),
    /// RFC 8610 Appendix D: `false` is `#7.20`.
    (.simple(SimpleSet(20...20)), false, true),
    /// `true` is `#7.21`, not `#7.20`.
    (.simple(SimpleSet(20...20)), true, false),
    /// Design §6.11.3: `#7.24` holds simple value 32.
    (.simple(SimpleSet(32...255)), .simple(32), true),
    /// `#7.24` does not hold `null`, 22.
    (.simple(SimpleSet(32...255)), .null, false),
    /// A float is not a simple value, whatever its value.
    (.simple(SimpleSet(22...22)), .double(22), false),
  ]

  @Test(arguments: valueSets)
  func valueSetsMatchItems(node: TypeNode, value: CBORValue, expected: Bool) throws {
    let arena = try Self.flatten(value)
    var budget = Budget(CDDLValidationOptions())
    let matches = try arena.scalarMatches(node, 0, in: Self.program, budget: &budget)
    #expect(matches == expected)
  }

  static let literalCharges: [(Int, Int32)] = [
    /// Design §6.13(1): comparing empty strings does no string work.
    (0, 0),
    /// A step for each 64 bytes started, so that no step covers more than 64 bytes.
    (1, 1),
    /// The most one step covers.
    (64, 1),
    /// One byte past a chunk starts the next.
    (65, 2),
    /// One byte short of two chunks.
    (127, 2),
  ]

  @Test(arguments: literalCharges)
  func comparingLiteralsCostsAStepPer64Bytes(length: Int, steps: Int32) throws {
    var program = Program()
    program.strings = [Array(repeating: 0x61, count: length)]
    let arena = try Self.flatten(.text(String(repeating: "a", count: length)))
    var budget = Budget(CDDLValidationOptions(maxSteps: Int(steps)))
    #expect(try arena.scalarMatches(.text(0), 0, in: program, budget: &budget))
    #expect(budget.steps == 0)
    guard steps > 0 else { return }
    var short = Budget(CDDLValidationOptions(maxSteps: Int(steps) - 1))
    #expect(throws: CDDLValidationError.limitExceeded(.steps)) {
      try arena.scalarMatches(.text(0), 0, in: program, budget: &short)
    }
  }

  @Test func comparingLongLiteralsCostsSteps() throws {
    let text = CBORValue.text(String(repeating: "a", count: 128))
    let arena = try Self.flatten([text, "b"])
    var budget = Budget(CDDLValidationOptions(maxSteps: 2))
    let shorter = try arena.scalarMatches(.text(2), 2, in: Self.program, budget: &budget)
    #expect(!shorter)
    #expect(budget.steps == 2)
    let same = try arena.scalarMatches(.text(2), 1, in: Self.program, budget: &budget)
    #expect(same)
    #expect(budget.steps == 0)
    #expect(throws: CDDLValidationError.limitExceeded(.steps)) {
      try arena.scalarMatches(.text(2), 1, in: Self.program, budget: &budget)
    }
  }
}
