import Testing

@testable import CDDL

/// RFC 8610 Appendix H: the two forms of the reputon of RFC 7071 read, and lower to the same tree.
@Suite struct RFC8610AppendixHTests {
  /// App. H: the verbose form, one named group per member.
  static let verbose = """
    reputation-object = {
      reputation-context,
      reputon-list
    }

    reputation-context = (
      application: text
    )

    reputon-list = (
      reputons: reputon-array
    )

    reputon-array = [* reputon]

    reputon = {
      rater-value,
      assertion-value,
      rated-value,
      rating-value,
      ? conf-value,
      ? normal-value,
      ? sample-value,
      ? gen-value,
      ? expire-value,
      * ext-value,
    }

    rater-value = ( rater: text )
    assertion-value = ( assertion: text )
    rated-value = ( rated: text )
    rating-value = ( rating: float16 )
    conf-value = ( confidence: float16 )
    normal-value = ( normal-rating: float16 )
    sample-value = ( sample-size: uint )
    gen-value = ( generated: uint )
    expire-value = ( expires: uint )
    ext-value = ( text => any )

    """

  /// App. H: the compact form, without commas.
  static let compact = """
    reputation-object = {
      application: text
      reputons: [* reputon]
    }

    reputon = {
      rater: text
      assertion: text
      rated: text
      rating: float16
      ? confidence: float16
      ? normal-rating: float16
      ? sample-size: uint
      ? generated: uint
      ? expires: uint
      * text => any
    }

    """

  static let reputon =
    "{(\"rater\" ^=> text, \"assertion\" ^=> text, \"rated\" ^=> text, \"rating\" ^=> float16, 0*1 \"confidence\" ^=> float16, 0*1 \"normal-rating\" ^=> float16, 0*1 \"sample-size\" ^=> uint, 0*1 \"generated\" ^=> uint, 0*1 \"expires\" ^=> uint, 0* text => any)}"

  @Test(arguments: [verbose, compact])
  func reads(source: String) throws {
    let program = try readCDDL(source)
    #expect(program.root == "reputation-object")
    #expect(dump(program, type: program.typeRules["reputon"]!) == Self.reputon)
  }

  @Test func verboseNamesItsGroups() throws {
    let program = try readCDDL(Self.verbose)
    #expect(program.groupRules.count == 12)
    #expect(dump(program, type: program.typeRules["reputation-object"]!) == "{(\"application\" ^=> text, \"reputons\" ^=> reputon-array)}")
  }
}
