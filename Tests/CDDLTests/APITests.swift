import CBOR
import Foundation
import Testing

@testable import CDDL

/// Design §4.2: the value types of the public API, and the checks `validate(cbor:)` makes before matching.
@Suite struct APITests {
  // MARK: Options

  @Test func defaults() {
    #expect(CDDLSchemaOptions().maxNodes == 1_000_000)
    let options = CDDLValidationOptions()
    #expect(options.maxSteps == 250_000)
    #expect(options.maxDecodedBytes == 65_536)
    #expect(options.maxDepth == CBORDecodingOptions.defaultMaxDepth)
  }

  static let bounds: [(Int, Int32)] = [
    /// Design §6.13: a bound inside `Int32` is kept.
    (7, 7),
    /// Design §6.13: `Int32.max` itself.
    (Int(Int32.max), Int32.max),
    /// Design §6.13: values above `Int32.max` act as `Int32.max`. On a 32-bit platform this row repeats the last.
    (Int.max, Int32.max),
    /// The design is silent on negative bounds: they act as 0.
    (-1, 0),
    /// As above, at the far end.
    (Int.min, 0),
  ]

  @Test(arguments: bounds)
  func boundsActInsideInt32(value: Int, limit: Int32) {
    #expect(CDDLSchemaOptions(maxNodes: value).nodeLimit == limit)
    let options = CDDLValidationOptions(maxSteps: value, maxDecodedBytes: value, maxDepth: value)
    #expect(options.stepLimit == limit)
    #expect(options.decodedByteLimit == limit)
    #expect(options.depthLimit == limit)
  }

  // MARK: Diagnostics

  static let span = CDDLSpan(source: "rfc9052.cddl", utf8Offsets: 1203..<1213, line: 66, column: 14)

  @Test func spanPrintsSourceLineAndColumn() {
    #expect(Self.span.description == "rfc9052.cddl:66:14")
  }

  @Test func diagnosticsCompareWithoutTheirMessage() {
    let diagnostic = CDDLDiagnostic(code: .undefinedName, message: "No rule named foo", span: Self.span)
    let reworded = CDDLDiagnostic(code: .undefinedName, message: "foo is not defined", span: Self.span)
    #expect(diagnostic == reworded)
    #expect(diagnostic.hashValue == reworded.hashValue)
    #expect(diagnostic != CDDLDiagnostic(code: .syntax, message: "No rule named foo", span: Self.span))
    #expect(diagnostic != CDDLDiagnostic(code: .undefinedName, message: "No rule named foo", span: nil))
    #expect(CDDLSchemaError(diagnostics: [diagnostic]) == CDDLSchemaError(diagnostics: [reworded]))
  }

  @Test func diagnosticsPrintWhereAndWhat() {
    let diagnostic = CDDLDiagnostic(code: .undefinedName, message: "No rule named foo", span: Self.span)
    #expect(diagnostic.description == "rfc9052.cddl:66:14: error: No rule named foo")
    let noRules = CDDLDiagnostic(code: .noRules, message: "No source defines a rule", span: nil)
    #expect(noRules.description == "error: No source defines a rule")
    #expect(CDDLSchemaError(diagnostics: [diagnostic, noRules]).description == "\(diagnostic)\n\(noRules)")
  }

  // MARK: Mismatches and paths

  @Test func mismatchesCompareWithoutTheirReason() {
    let mismatch = CDDLMismatch(path: CDDLPath(components: []), rule: "COSE_Sign1", span: Self.span, reason: "3 elements, not 4")
    let reworded = CDDLMismatch(path: CDDLPath(components: []), rule: "COSE_Sign1", span: Self.span, reason: "too short")
    #expect(mismatch == reworded)
    #expect(mismatch.hashValue == reworded.hashValue)
    #expect(mismatch != CDDLMismatch(path: CDDLPath(components: [.index(0)]), rule: "COSE_Sign1", span: Self.span, reason: ""))
    #expect(CDDLValidationError.mismatch(mismatch) == .mismatch(reworded))
    #expect(mismatch.description == "/ does not match COSE_Sign1 at rfc9052.cddl:66:14: 3 elements, not 4")
    #expect(CDDLValidationError.mismatch(mismatch).description == mismatch.description)
  }

  static let paths: [([CDDLPath.Component], String)] = [
    /// The top-level value itself.
    ([], "/"),
    /// Array elements and a text key in RFC 8949 §8 diagnostic notation.
    ([.index(1), .index(4), .member("kid")], #"/1/4/"kid""#),
    /// An integer key, and a key itself rather than its value.
    ([.member(4), .memberKey(-1)], "/4/key(-1)"),
    /// The content of tag 18 (RFC 9052 §4.2), then an item that `.cbor` decoded (RFC 8610 §3.8.4).
    ([.tagContent(18), .decoded, .index(0)], "/#6.18/decoded/0"),
    /// A key longer than 64 characters is cut to 64.
    ([.member(.text(String(repeating: "a", count: 100)))], "/\"" + String(repeating: "a", count: 60) + "..."),
  ]

  @Test(arguments: paths)
  func pathsPrintForPeople(components: [CDDLPath.Component], text: String) {
    #expect(CDDLPath(components: components).description == text)
  }

  @Test func validationErrorsPrintDifferently() {
    let errors: [CDDLValidationError] = [
      .unknownRule("COSE_Sign1"), .noRoot, .limitExceeded(.steps), .limitExceeded(.decodedBytes), .limitExceeded(.depth),
      .invalidCBOR(.truncated),
    ]
    #expect(Set(errors.map(\.description)).count == errors.count)
    #expect(CDDLValidationError.invalidCBOR(.truncated).description.contains(CBORError.truncated.description))
  }

  // MARK: Top-level bytes

  @Test func bytesOverTheBudgetAreRefusedBeforeDecoding() throws {
    let options = CDDLValidationOptions(maxDecodedBytes: 2)
    // Not even well-formed: the count is checked first.
    #expect(throws: CDDLValidationError.limitExceeded(.decodedBytes)) { try decodeInstance(hex("ffffff"), options: options) }
    let (value, rest) = try decodeInstance(hex("8101"), options: options)
    #expect(value == [1])
    #expect(rest == CDDLValidationOptions(maxDecodedBytes: 0))
  }

  @Test func theTopLevelBytesAreSpentFromTheBudget() throws {
    let (_, rest) = try decodeInstance(hex("6161"), options: CDDLValidationOptions(maxDecodedBytes: .max))
    #expect(rest.maxDecodedBytes == Int(Int32.max) - 2)
  }

  static let depths: [(Int, String, Bool)] = [
    /// RFC 8949 §3: the top-level item counts as one level.
    (1, "80", true),
    /// Each array nested inside counts one more.
    (2, "8180", true),
    /// One level too deep.
    (2, "818180", false),
    /// A tag nests its content too.
    (2, "c1c100", false),
    /// No level at all is allowed.
    (0, "00", false),
  ]

  @Test(arguments: depths)
  func nestingBeyondMaxDepthIsTheDepthLimit(maxDepth: Int, item: String, decodes: Bool) throws {
    let options = CDDLValidationOptions(maxDepth: maxDepth)
    if decodes {
      _ = try decodeInstance(hex(item), options: options)
    } else {
      #expect(throws: CDDLValidationError.limitExceeded(.depth)) { try decodeInstance(hex(item), options: options) }
    }
  }

  static let invalidItems: [(String, CBORError)] = [
    /// RFC 8949 §3: empty input holds no item.
    ("", .truncated),
    /// RFC 8949 §5.6: a map that repeats a key.
    ("a201000100", .duplicateMapKey),
    /// RFC 8949 §5.3.1: a text string that is not UTF-8.
    ("62c328", .invalidUTF8),
    /// RFC 8949 §5: a second item after the first.
    ("0000", .trailingBytes),
  ]

  @Test(arguments: invalidItems)
  func bytesThatAreNotOneItemAreInvalidCBOR(item: String, error: CBORError) {
    #expect(throws: CDDLValidationError.invalidCBOR(error)) { try decodeInstance(hex(item), options: CDDLValidationOptions()) }
  }

  /// RFC 8949 Appendix F: a break outside an indefinite-length item is not well-formed.
  @Test func malformedBytesAreInvalidCBOR() {
    let error = #expect(throws: CDDLValidationError.self) { try decodeInstance(hex("ff"), options: CDDLValidationOptions()) }
    guard case .invalidCBOR(.malformed) = error else {
      Issue.record("ff threw \(String(describing: error))")
      return
    }
  }
}

private func hex(_ string: String) -> Data {
  precondition(string.count % 2 == 0, "hex literal has an odd number of digits")
  var bytes = Data(capacity: string.count / 2)
  var index = string.startIndex
  while index < string.endIndex {
    let next = string.index(index, offsetBy: 2)
    bytes.append(UInt8(string[index..<next], radix: 16)!)
    index = next
  }
  return bytes
}
