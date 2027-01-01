import Foundation
import Testing

@testable import CDDL

/// Design §10.3, the schema half: every manifest row whose expected verdict is SCHEMA gets no verdict because of its
/// schema, with the diagnostic code its note names when reading fails, and every other row's schema reads and names
/// its rule. Runs where the test files are on disk, so not in a WASI runner.
@Suite struct DifferentialSchemaTests {
  struct Row: Sendable, CustomTestStringConvertible {
    let id: String
    let schema: String
    let rule: String
    let expected: String
    let note: String
    var testDescription: String { id }
  }

  /// The names of ``CDDLDiagnostic/Code``'s cases that reading gives.
  static let codes: Set<String> = [
    "syntax", "undefinedName", "duplicateRule", "kindMismatch", "genericArguments", "leftRecursion", "unknownControl",
    "invalidControl", "unsupported", "limitExceeded", "noRules",
  ]

  static let folder = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "Differential")

  static let rows: [Row] = {
    guard let manifest = try? String(contentsOf: folder.appending(path: "manifest.tsv"), encoding: .utf8) else { return [] }
    return manifest.split(separator: "\n").drop { $0.hasPrefix("#") }.dropFirst().map { line in
      let columns = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
      return Row(id: columns[0], schema: columns[1], rule: columns[2], expected: columns[6], note: columns[7])
    }
  }()

  #if !os(WASI)
    @Test func findsTheManifest() {
      #expect(Self.rows.count > 500)
    }
  #endif

  @Test(arguments: rows)
  func readsTheSchema(row: Row) throws {
    // An inline schema's file is its one line and a LF.
    let text =
      row.schema.hasPrefix("schemas/")
      ? try String(contentsOf: Self.folder.appending(path: row.schema), encoding: .utf8) : row.schema + "\n"
    let program: Program
    do throws(CDDLSchemaError) {
      program = try readCDDL(text)
    } catch {
      #expect(row.expected == "SCHEMA", "\(error)")
      // The first word of the note that names a code.
      let code = row.note.split { !$0.isLetter }.first { Self.codes.contains(String($0)) }
      #expect(code.map(String.init) == "\(error.diagnostics[0].code)", "\(error)")
      return
    }
    // SCHEMA also covers .noRoot and .unknownRule from validate (manifest header).
    let rule = row.rule.isEmpty ? program.root : row.rule
    #expect((rule.flatMap { program.typeRules[$0] } == nil) == (row.expected == "SCHEMA"))
  }
}
