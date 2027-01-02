import CBOR
import Testing

@testable import CDDL

/// Design §10.5: the helpers FuzzCDDL builds its inputs and invariants from.
@Suite struct FuzzingTests {
  @Test func reversingMapsReversesEveryMapAndNothingElse() throws {
    let inner: CBORValue = ["x": 1, "y": [2, 3]]
    let value: CBORValue = [.tagged(24, ["a": inner, "b": 4]), [5, 6]]
    let reversed = reversingMaps(value)
    #expect(reversed == value)

    guard case .array(let elements) = reversed, case .tagged(24, .map(let outer)) = elements[0] else {
      Issue.record("\(reversed) lost its shape")
      return
    }
    #expect(outer.keys == ["b", "a"])
    #expect(outer["a"]?.mapValue?.keys == ["y", "x"])
    #expect(elements[1] == [5, 6])
  }

  static let literals: [(String, String)] = [
    /// RFC 9682 §2.2, SESC: `\"` and `\\`.
    (#"a"b\"#, #""a\"b\\""#),
    /// RFC 9682 §2.2, hexchar: a scalar outside printable ASCII as `\u{…}`.
    ("\u{E9}\n", #""\u{E9}\u{A}""#),
    /// RFC 9682 §2.2, hexscalar: beyond the Basic Multilingual Plane.
    ("\u{1F600}", #""\u{1F600}""#),
  ]

  @Test(arguments: literals)
  func textLiteralsEscape(text: String, literal: String) {
    #expect(cddlTextLiteral(text) == literal)
  }

  @Test func expansionGrowsFromPairs() {
    let empty = [UInt8]().withUnsafeBytes { fuzzExpansion($0) }
    #expect(empty.schema.contains("choice = 0\n"))
    #expect(empty.instance == [0, .map(CBORMap()), [0]])

    // One pair of each fragment, each repeated once.
    let grown = ([0, 0, 0, 1, 0, 2] as [UInt8]).withUnsafeBytes { fuzzExpansion($0) }
    #expect(grown.instance.arrayValue?[0] == 40)
    #expect(grown.instance.arrayValue?[1].mapValue?.count == 10)
    #expect(grown.schema.contains("g40 = (int)\n"))
  }

  @Test func expansionStopsAtItsCaps() {
    // Each fragment repeated 256 times, far past its cap.
    let largest = ([255, 0, 255, 1, 255, 2] as [UInt8]).withUnsafeBytes { fuzzExpansion($0) }
    #expect(largest.instance.arrayValue?[0] == 999)
    #expect(largest.instance.arrayValue?[1].mapValue?.count == 150)
    #expect(largest.schema.contains("g1000 = (int)\n"))
  }

  /// At its caps, mode 5 still gets a verdict, for its instance and for the instance with reversed maps.
  @Test func largestExpansionMatchesWithinTheSteps() throws {
    let largest = ([255, 0, 255, 1, 255, 2] as [UInt8]).withUnsafeBytes { fuzzExpansion($0) }
    let schema = try CDDLSchema(sources: [CDDLSource(name: "fuzz.cddl", text: largest.schema)], options: fuzzSchemaOptions)
    try schema.validate(largest.instance, options: fuzzValidationOptions)
    try schema.validate(reversingMaps(largest.instance), options: fuzzValidationOptions)
  }
}
