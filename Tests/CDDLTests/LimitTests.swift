import CBOR
import Foundation
import Testing

@testable import CDDL

/// Design §10.1, the machine's part: inputs that reach each bound, with the exact case, and step counts that show how
/// the work grows. Step counts, never wall time.
@Suite struct LimitTests {
  /// `a_i = a_{i+1} / a_{i+1}`, `a_k = int`: 2^k leaves without the memo (design §6.6).
  static func typeChoice(_ k: Int) -> (IRBuilder, TypeID) {
    var build = IRBuilder()
    var next = build.int()
    for _ in 0..<k { next = build.ref(build.choice(next, next)) }
    return (build, next)
  }

  /// Design §6.6: the memo answers each (rule, item) once, so k = 40 takes a few steps per level.
  @Test func anExponentialTypeChoiceIsAnsweredByTheMemo() throws {
    let (build, root) = Self.typeChoice(40)
    let fail = try build.run("x", root)
    let pass = try build.run(1, root)
    #expect(!fail.matched)
    #expect(pass.matched)
    let (smaller, smallerRoot) = Self.typeChoice(39)
    let perLevel = try fail.steps - smaller.run("x", smallerRoot).steps
    // The ref, its choice, the ref again after the first alternative, the memo's answer for the second, the choice
    // twice more.
    #expect(perLevel == 6)
    #expect(fail.steps == 1 + 40 * 6 + 1)
  }

  /// `{g_0}`, `g_i = (g_{i+1} // g_{i+1})`, `g_k = ("x" => int)`: map groups have no memo in 0.1 (Q11).
  static func mapGroupChoice(_ k: Int) -> (IRBuilder, TypeID) {
    var build = IRBuilder()
    var next = build.entry(1, 1, build.text("x"), build.int())
    for _ in 0..<k { next = build.ref(group: build.choice(groups: next, next)) }
    let root = build.map(next)
    return (build, root)
  }

  /// Design §6.10, Q11: k = 20 needs 2^20 evaluations, so there is no verdict at the default bound.
  @Test func anExponentialMapGroupChoiceReachesTheStepLimit() throws {
    let value = cborMap([("x", "s")])
    var steps: [Int] = []
    for k in 8...12 {
      let (build, root) = Self.mapGroupChoice(k)
      let run = try build.run(value, root)
      #expect(!run.matched)
      steps.append(run.steps)
    }
    // Each level doubles the work below it.
    for (smaller, larger) in zip(steps, steps.dropFirst()) {
      #expect(larger > 2 * smaller - 10 && larger < 2 * smaller + 10)
    }
    let (build, root) = Self.mapGroupChoice(20)
    #expect(throws: CDDLValidationError.limitExceeded(.steps)) { try build.run(value, root) }
  }

  /// `{* (tstr => int // tstr => tstr)}`, a bounded type key, so picked in key order (design §6.4.3).
  static func twoTypes() -> (IRBuilder, TypeID) {
    var build = IRBuilder()
    let ints = build.entry(1, 1, build.tstr(), build.int())
    let texts = build.entry(1, 1, build.tstr(), build.tstr())
    let root = build.map(build.repetition(0, -1, build.choice(groups: ints, texts)), keyOrder: true)
    return (build, root)
  }

  /// Half the members have int values and half text values, with the int-valued keys first in key order or last.
  static func halves(_ count: Int, intsFirst: Bool) -> CBORValue {
    var members: [(CBORValue, CBORValue)] = []
    for k in 0..<count / 2 {
      members.append((.text("\(intsFirst ? "b" : "a")\(100_000 + k)"), "v"))
      members.append((.text("\(intsFirst ? "a" : "b")\(100_000 + k)"), CBORValue(k)))
    }
    return cborMap(members)
  }

  /// Design §6.4.4 (finding A-F3): candidate lists never reread a member, whichever values come first in key order.
  @Test(arguments: [false, true])
  func sixteenThousandMembersTakeLinearWork(intsFirst: Bool) throws {
    let (build, root) = Self.twoTypes()
    let options = CDDLValidationOptions(maxSteps: 1_000_000)
    let large = try build.run(Self.halves(16_000, intsFirst: intsFirst), root, options: options)
    let small = try build.run(Self.halves(8_000, intsFirst: intsFirst), root, options: options)
    #expect(large.matched)
    #expect(small.matched)
    // k log k for the key order, linear for the rest: a quadratic scan would take 4 times the steps.
    #expect(Double(large.steps) / Double(small.steps) < 2.2)
    // The default bound gives no verdict at this size: design Q10 asks callers to raise it for large maps.
    #expect(throws: CDDLValidationError.limitExceeded(.steps)) {
      try build.run(Self.halves(16_000, intsFirst: intsFirst), root)
    }
  }

  /// `{* ((tstr => int, tstr => tstr) // tstr => any)}` with every value an int: the first alternative takes a member
  /// and gives it back each time.
  @Test func undoneCandidatesAreNotReread() throws {
    var build = IRBuilder()
    let pair = build.sequence(build.entry(1, 1, build.tstr(), build.int()), build.entry(1, 1, build.tstr(), build.tstr()))
    let root = build.map(build.repetition(0, -1, build.choice(groups: pair, build.entry(1, 1, build.tstr(), build.any()))), keyOrder: true)
    func steps(_ count: Int) throws -> Int {
      let value = cborMap((0..<count).map { (.text("k\(100_000 + $0)"), CBORValue($0)) })
      let run = try build.run(value, root, options: CDDLValidationOptions(maxSteps: 10_000_000))
      #expect(run.matched)
      return run.steps
    }
    let (one, two, four) = (try steps(1_000), try steps(2_000), try steps(4_000))
    // Design §6.10: O(log k) per pick and undo, so each doubling takes a little over twice the steps (finding A-F3
    // measured about 4 times with a cursor).
    #expect(Double(two) / Double(one) < 2.2)
    #expect(Double(four) / Double(two) < 2.2)
  }

  /// A choice of `types` maps, each `{0 ^ => n}` with an n that no member has, against one map of `members` members.
  static func manyMapTypes(_ types: Int, members: Int) throws -> (matched: Bool, steps: Int) {
    var build = IRBuilder()
    var alternatives: [TypeID] = []
    for n in 0..<types {
      alternatives.append(build.map(build.entry(1, 1, build.integer(0), cut: true, build.integer(Int64(n + 1)))))
    }
    let root = build.type(.choice(build.program.addList(alternatives)))
    let value = cborMap((0..<members).map { (CBORValue($0), 0) })
    let run = try build.run(value, root)
    return (run.matched, run.steps)
  }

  /// Design §6.4.4 (finding B-F8): the map's index is built once for all its matches, so 4 000 map types cost a few
  /// steps each against 20 000 members, and the work is charged.
  @Test func manyMapTypesShareOneIndex() throws {
    let full = try Self.manyMapTypes(4_000, members: 20_000)
    let half = try Self.manyMapTypes(2_000, members: 20_000)
    let fewer = try Self.manyMapTypes(4_000, members: 10_000)
    #expect(!full.matched)
    // Each map type: the choice, the map, its entry, the value, the entry's cut, the map again.
    #expect((full.steps - half.steps) % 2_000 == 0)
    #expect((full.steps - half.steps) / 2_000 == 6)
    // Each member: its key and value flattened, and an entry in the index; and a step per 64 of the map's flags.
    #expect(full.steps - fewer.steps == 10_000 * 3 + (20_000 + 63) / 64 - (10_000 + 63) / 64)
  }

  /// Design §6.13: looking a literal key up in the index of a map of more than 8 members hashes the literal, so
  /// the lookup costs a step for each 64 of its bytes started, as comparing it with a key would.
  @Test func literalKeyLookupsPayForTheLiteral() throws {
    func steps(_ length: Int) throws -> Int {
      var build = IRBuilder()
      let literal = build.text(String(repeating: "k", count: length))
      let root = build.map(build.sequence(build.entry(0, 1, literal, build.int()), build.entry(0, -1, build.tstr(), build.any())))
      let run = try build.run(cborMap((0..<9).map { (.text("m\($0)"), .null) }), root)
      #expect(run.matched)
      return run.steps
    }
    #expect(try steps(6_400) - steps(1) == 100 - 1)
  }

  /// A schema whose controller or literal key is behind `links` `.ref`s.
  typealias Aliased = @Sendable (inout IRBuilder, _ links: Int) -> TypeID

  static let aliasChains: [(Aliased, CBORValue, Int)] = [
    /// RFC 8610 §3.8.6: `.lt` reads its controller at each of the 3 elements.
    ({ b, k in b.array(b.entry(0, -1, b.control(.lt, b.int(), b.alias(b.integer(10), links: k)))) }, [1, 2, 3], 3),
    /// `.ne` with a constant controller.
    ({ b, k in b.array(b.entry(0, -1, b.control(.ne, b.int(), b.alias(b.integer(10), links: k)))) }, [1, 2, 3], 3),
    /// `.eq` with a controller that is no constant, which it then matches as a type through the same `.ref`s.
    ({ b, k in b.array(b.entry(0, -1, b.control(.eq, b.int(), b.alias(b.range(0, 5), links: k)))) }, [1, 2, 3], 3 + 3 * 2),
    /// RFC 8610 §3.8.1: `uint .size N`.
    ({ b, k in b.array(b.entry(0, -1, b.control(.size, b.uint(), b.alias(b.integer(1), links: k)))) }, [1, 2, 3], 3),
    /// Design §6.4.4: a literal key, looked up once per validation.
    ({ b, k in b.map(b.entry(1, 1, b.alias(b.text("a"), links: k), b.int())) }, ["a": 1], 1),
  ]

  /// Design §6.13: following a `.ref` is work, so a controller or a literal key behind a chain of them costs a step
  /// for each `.ref` each time it is read.
  @Test(arguments: aliasChains)
  func aliasChainsArePaidForEachLink(schema: Aliased, value: CBORValue, reads: Int) throws {
    func steps(_ links: Int) throws -> Int {
      var build = IRBuilder()
      let root = schema(&build, links)
      let run = try build.run(value, root)
      #expect(run.matched)
      return run.steps
    }
    #expect(try steps(10) - steps(0) == 10 * reads)
  }

  /// `t = bstr .cbor t / int` over byte strings nested `levels` deep around 0, and the bytes that decoding every
  /// level takes.
  static func nestedPayloads(_ levels: Int) -> (IRBuilder, TypeID, CBORValue, Int) {
    var build = IRBuilder()
    let t = build.forward()
    build.close(t, build.choice(build.control(.cbor, build.bstr(), t), build.int()))
    var encoded = Data([0x00])
    var total = encoded.count
    for _ in 1..<levels {
      encoded = CBORValue.bytes(encoded).encoded
      total += encoded.count
    }
    return (build, t, .bytes(encoded), total)
  }

  /// Design §6.13: every payload counts against maxDecodedBytes, so nesting that decodes the same bytes again at
  /// each level stops without a verdict, quadratically soon.
  @Test func nestedPayloadsReachTheDecodedByteLimit() throws {
    let (build, root, value, total) = Self.nestedPayloads(100)
    let run = try build.run(value, root)
    #expect(run.matched)
    #expect(Int(65_536 - run.machine.budget.decodedBytes) == total)
    let (deeper, deeperRoot, deeperValue, deeperTotal) = Self.nestedPayloads(300)
    #expect(deeperTotal > 65_536)
    #expect(throws: CDDLValidationError.limitExceeded(.decodedBytes)) { try deeper.run(deeperValue, deeperRoot) }
    #expect(try deeper.run(deeperValue, deeperRoot, options: CDDLValidationOptions(maxDecodedBytes: deeperTotal)).matched)
  }

  /// `{1*1 any => any, * any => any}` with a key nested `depth` arrays deep.
  static func deepKey(_ depth: Int, keyOrder: Bool) -> (IRBuilder, TypeID, CBORValue) {
    var build = IRBuilder()
    let group = build.sequence(build.entry(1, 1, build.any(), build.any()), build.entry(0, -1, build.any(), build.any()))
    let root = build.map(group, keyOrder: keyOrder)
    var key: CBORValue = 0
    for _ in 1..<depth { key = [key] }
    return (build, root, cborMap([(key, 1), (2, 3)]))
  }

  /// Design §6.4.3, §6.13: encoding a key recurses, so a key deeper than maxDepth gives no verdict when its order is
  /// needed, and is never encoded when it is not.
  @Test func keysDeeperThanMaxDepthAreNotSorted() throws {
    let (build, root, value) = Self.deepKey(200, keyOrder: true)
    #expect(throws: CDDLValidationError.limitExceeded(.depth)) { try build.run(value, root, options: CDDLValidationOptions(maxDepth: 199)) }
    #expect(try build.run(value, root, options: CDDLValidationOptions(maxDepth: 200)).matched)
    let (wire, wireRoot, wireValue) = Self.deepKey(200, keyOrder: false)
    #expect(try wire.run(wireValue, wireRoot, options: CDDLValidationOptions(maxDepth: 1)).matched)
  }

  /// Design §10.1 (finding B-F9): `t = [* t]` over 10^6 nested arrays, a global never freed (ArenaTests'), matches
  /// without recursion and reports the innermost item.
  @Test func aMillionLevelsMatchWithoutRecursion() throws {
    var build = IRBuilder()
    let t = build.forward()
    build.close(t, build.array(build.entry(0, -1, t)))
    var program = build.program
    program.typeRules["t"] = t
    let schema = SchemaStorage(program: program)
    #expect(throws: CDDLValidationError.limitExceeded(.steps)) {
      try runValidation(schema, value: deeplyNested, rule: "t", options: CDDLValidationOptions())
    }
    do throws(CDDLValidationError) {
      _ = try runValidation(schema, value: deeplyNested, rule: "t", options: CDDLValidationOptions(maxSteps: 10_000_000))
      Issue.record("0 is not an array")
    } catch .mismatch(let mismatch) {
      #expect(mismatch.path.components.count == 1_000_000)
    } catch {
      Issue.record("\(error)")
    }
  }
}
