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
    (.tagged(3, .bytes(Data())), [.bignum(negative: true), .bytes]),
    /// Tag 2 over anything else is a plain tag.
    (.tagged(2, "x"), [.tag(2), .text]),
    (.tagged(4, .bytes(Data())), [.tag(4), .bytes]),
    /// Major type 7: simple values, with false, true, null and undefined as 20 to 23.
    (.simple(16), [.simple(16)]),
    (.simple(255), [.simple(255)]),
    (false, [.simple(20)]),
    (true, [.simple(21)]),
    (.null, [.simple(22)]),
    (.undefined, [.simple(23)]),
    /// Floats of every width as binary64 bits, the sign of zero and a NaN's payload kept.
    (.float(1.5), [.float((1.5).bitPattern)]),
    (.double(-0.0), [.float(0x8000_0000_0000_0000)]),
    (.float(Float(bitPattern: 0x7FA0_0001)), [.float(0x7FF4_0000_2000_0000)]),
    /// A `.raw` item is the item its bytes decode to.
    (raw([0x82, 0x01, 0x61, 0x61]), [.array, .uint(1), .text]),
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
    /// One step per item (design §6.1).
    (0, 1),
    ([], 1),
    ([1, [2, 3], ["a": 4]], 8),
    /// A bignum is a tag and its byte string.
    (.tagged(2, .bytes(Data([1]))), 2),
    /// A `.raw` item costs the items it decodes to.
    (raw([0x82, 0x01, 0x02]), 3),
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
    (.double(0.0), .double(-0.0), true),
    /// Erratum 8589: NaNs are equal when their sign and payload are.
    (.double(.nan), .float(.nan), true),
    (.double(.nan), .double(-.nan), false),
    (.double(Double(bitPattern: 0x7FF8_0000_0000_0001)), .double(.nan), false),
    /// Integers stay apart from floats.
    (1, .double(1), false),
    (.unsigned(0), .negative(0), false),
    (.negative(.max), .negative(.max), true),
    /// Text compares by UTF-8 bytes, not by canonical equivalence, and is not a byte string.
    ("\u{E9}", "e\u{301}", false),
    ("a", .bytes(Data("a".utf8)), false),
    (.bytes(Data([1])), .bytes(Data([1])), true),
    /// Simple values.
    (.null, .undefined, false),
    (false, .bool(false), true),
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
    #expect(arena.scalarKey(1) == nil)
    #expect(arena.scalarKey(2) == .bytes([1]))
    #expect(arena.scalarKey(3) == .text(Array("kid".utf8)))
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
    (.never, 0, false),
    /// `#0` is major type 0; App. D: a bignum is not a `uint`.
    (.majors(1), 0, true),
    (.majors(1), -1, false),
    (.majors(1), bignumFive, false),
    (.majors(1 << 6), bignumFive, true),
    (.majors(1 << 7), .double(1), true),
    (.majors(1 << 7), .null, true),
    /// Design §6.11.3: `#0.24` is 0...255, so it matches 1.
    (.head(major: 0, ai: 24), 1, true),
    (.head(major: 0, ai: 24), 255, true),
    (.head(major: 0, ai: 24), 256, false),
    (.head(major: 0, ai: 5), 5, true),
    (.head(major: 0, ai: 5), 6, false),
    (.head(major: 0, ai: 5), -6, false),
    (.head(major: 0, ai: 27), .unsigned(.max), true),
    (.head(major: 1, ai: 0), -1, true),
    (.head(major: 1, ai: 25), -65_536, true),
    (.head(major: 1, ai: 25), -65_537, false),
    /// `#2.n` and `#3.n` count bytes, `#4.n` elements, `#5.n` members.
    (.head(major: 2, ai: 1), .bytes(Data([1])), true),
    (.head(major: 2, ai: 1), .bytes(Data()), false),
    (.head(major: 2, ai: 1), "a", false),
    (.head(major: 3, ai: 24), text255, true),
    (.head(major: 3, ai: 24), text256, false),
    (.head(major: 3, ai: 2), "\u{E9}", true),
    (.head(major: 4, ai: 2), [1, 2], true),
    (.head(major: 4, ai: 2), [1], false),
    (.head(major: 5, ai: 1), [1: 2], true),
    (.head(major: 5, ai: 0), .map(CBORMap()), true),
    /// Design §6.11.1: integers of major types 0 and 1; Q4: a bignum matches no literal, even with the same value.
    (.integers(IntegerSet(Int65(5))), 5, true),
    (.integers(IntegerSet(Int65(5))), bignumFive, false),
    (.integers(IntegerSet(Int65(5))), .tagged(2, .bytes(Data([0x00, 0x05]))), false),
    (.integers(IntegerSet(Int65(0), .max, exclusive: false)), .tagged(2, .bytes(Data([1, 0, 0, 0, 0, 0, 0, 0, 0]))), false),
    (.integers(IntegerSet(.min)), .negative(.max), true),
    (.integers(IntegerSet(.max)), .unsigned(.max), true),
    (.integers(IntegerSet(.max)), .negative(.max), false),
    /// RFC 8610 §2.2.1: `1` does not include any float.
    (.integers(IntegerSet(Int65(5))), .double(5), false),
    (.floats(FloatSet(5)), 5, false),
    /// Design §6.11.2: floats by IEEE value and as value sets.
    (.floats(FloatSet(0.0)), .double(-0.0), true),
    (.floats(FloatSet(width: .half)), .float(65_504), true),
    (.floats(FloatSet(width: .half)), .double(65_505), false),
    (.floats(FloatSet(width: .single)), .double(65_505), true),
    /// Text and byte string literals, byte by byte.
    (.text(0), "abc", true),
    (.text(0), "abd", false),
    (.text(0), "ab", false),
    (.text(0), .bytes(Data("abc".utf8)), false),
    (.bytes(1), .bytes(Data([1, 2, 3])), true),
    (.bytes(1), .bytes(Data([1, 2])), false),
    (.bytes(1), [1, 2, 3], false),
    /// RFC 8610 Appendix D: `false` is `#7.20`.
    (.simple(SimpleSet(20...20)), false, true),
    (.simple(SimpleSet(20...20)), true, false),
    (.simple(SimpleSet(32...255)), .simple(32), true),
    (.simple(SimpleSet(32...255)), .null, false),
    (.simple(SimpleSet(22...22)), .double(22), false),
  ]

  @Test(arguments: valueSets)
  func valueSetsMatchItems(node: TypeNode, value: CBORValue, expected: Bool) throws {
    let arena = try Self.flatten(value)
    var budget = Budget(CDDLValidationOptions())
    let matches = try arena.scalarMatches(node, 0, in: Self.program, budget: &budget)
    #expect(matches == expected)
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
