import Testing

@testable import CDDL

/// RFC 8610 Appendix C `rule` and `assignt`, §3.9 sockets and plugs, §2.2.4 the root, and the kinds of names (design
/// §5.4), as the IR holds them. Trees are written as ``dump(_:type:)`` renders them.
@Suite struct RFC8610RuleTests {
  // MARK: Plugs and sockets (design §5.4 items 2 and 4)

  static let resolutions: [(String, String, String)] = [
    /// App. C item 2: `/=` joins the choices in the order of the rules; it may be the first definition (DT-26).
    ("a = b\nb /= int\nb /= tstr", "b", "(int / tstr)"),
    /// §3.9: `=` may define a socket, and `/=` then adds to it (DT-26).
    ("a = $s\n$s = int\n$s /= tstr", "$s", "(int / tstr)"),
    /// §3.9: `//=` joins group choices in order.
    ("a = {* $$e}\n$$e //= (x: int)\n$$e //= (y: tstr)", "a", "{0* (\"x\" ^=> int // \"y\" ^=> tstr)}"),
    /// §3.9: a plug may name a type for a group socket, which is then a one-entry group.
    ("a = [$$e]\n$$e //= int", "a", "[int]"),
    /// App. C: a plug on a rule defined by `=` adds a choice after it.
    ("a = int\na /= tstr", "a", "(int / tstr)"),
    /// §3.9: an undefined type socket is an empty type choice.
    ("a = [* $s]", "a", "[0* never]"),
    /// §3.9: an undefined group socket is an empty group choice, which `*` still matches.
    ("a = {* $$g}", "a", "{0* never}"),
    /// §3.9: as a choice with other types, an undefined socket adds nothing that matches.
    ("a = int / $s", "a", "(int / never)"),
    /// App. C `assignt`: `=` with the same expression again reads (DT-15).
    ("a = int\na =  int ; again", "a", "int"),
    /// App. C `rule`: `a = b` takes the kind of b, here a group.
    ("a = {b}\nb = c\nc = (x: int)", "a", "{\"x\" ^=> int}"),
    /// App. C `rule`: `a = (b)` is a type when b is a type.
    ("a = [b]\nb = (int)", "a", "[b]"),
    /// App. C `rule`: `a = (b)` is a group when b is a group.
    ("a = {b}\nb = (c)\nc = (x: int)", "a", "{\"x\" ^=> int}"),
    /// App. C `rule`: a group rule used as an entry, with an occurrence.
    ("a = [* g]\ng = (int, tstr)", "a", "[0* (int, tstr)]"),
    /// App. D: the prelude follows the specification, so it may use prelude names anywhere.
    ("a = [tdate, bool]", "a", "[(tdate, bool)]"),
    /// §3.9 Figure 12: plugs may come after the rule that uses the socket.
    (
      "PersonalData = {\n  ? displayName: tstr,\n  NameComponents,\n  ? age: uint,\n  * $$personaldata-extensions\n}\nNameComponents = (\n  ? firstName: tstr,\n  ? familyName: tstr,\n)\n$$personaldata-extensions //= (\n  favorite-salsa: tstr,\n)\n$$personaldata-extensions //= (\n  shoesize: uint,\n)",
      "PersonalData",
      "{(0*1 \"displayName\" ^=> tstr, (0*1 \"firstName\" ^=> tstr, 0*1 \"familyName\" ^=> tstr), 0*1 \"age\" ^=> uint, 0* (\"favorite-salsa\" ^=> tstr // \"shoesize\" ^=> uint))}"
    ),
  ]

  @Test(arguments: resolutions)
  func resolvesNamesAndPlugs(source: String, rule: String, tree: String) {
    #expect(dumpRule(source, rule) == tree)
  }

  @Test func plugsJoinAcrossSourcesInOrder() throws {
    let schema = try CDDLSchema(sources: [
      CDDLSource(name: "a", text: "a = $s\n$s /= int"),
      CDDLSource(name: "b", text: "$s /= tstr"),
      CDDLSource(name: "c", text: "$s /= bool"),
    ])
    let program = schema.storage.program
    #expect(dump(program, type: program.typeRules["$s"]!) == "(int / tstr / bool)")
  }

  // MARK: The root (design §5.4 item 5)

  static let roots: [(String, String?)] = [
    /// §2.2.4: the first rule.
    ("a = int\nb = tstr", "a"),
    /// DT-49: the first rule without generic parameters.
    ("g<T> = [T]\na = g<int>", "a"),
    /// DT-49: a plug may be the root.
    ("$s /= int\na = $s", "$s"),
    /// §2.2.4: no group can be the root.
    ("g = (x: int)\na = {g}", nil),
    /// §2.2.4: a rule that names a group is a group too.
    ("a = b\nb = (x: int)", nil),
    /// App. D: the prelude follows the specification, so none of its rules is a root.
    ("g<T> = [T]", nil),
  ]

  @Test(arguments: roots)
  func picksTheRoot(source: String, root: String?) throws {
    #expect(try readCDDL(source).root == root)
  }

  @Test func sortsNamesByWhatTheyAre() throws {
    let program = try readCDDL("a = {g}\ng = (x: int)\nh<T> = [T]\n$$e //= (y: int)")
    #expect(program.typeRules["a"] != nil)
    #expect(program.typeRules["int"] != nil)
    #expect(program.groupRules == ["g", "$$e"])
    #expect(program.genericRules == ["h"])
  }

  // MARK: Where nodes come from

  @Test func nodesKnowTheirRuleAndSpan() throws {
    let program = try readCDDL("a = [b]\nb = tstr .size 3")
    guard case .ref(let body) = program.types[Int(program.typeRules["b"]!)], case .control = program.types[Int(body)] else {
      Issue.record("b is not a control")
      return
    }
    let origin = program.typeOrigins[Int(body)]
    #expect(program.ruleNames[Int(origin.rule)] == "b")
    #expect(program.spanTable[Int(origin.span)] == CDDLSpan(source: "t", utf8Offsets: 12..<24, line: 2, column: 5))
    // The prelude has no spans (design §5.6).
    #expect(program.typeOrigins[Int(program.typeRules["tstr"]!)].span == -1)
  }

  @Test func spansMatchTheSyntaxTree() throws {
    // Several sources, lines and non-ASCII text, so that the one sweep over each source has to count columns in
    // scalars and restart per source.
    let ast = try AST(parsing: [
      CDDLSource(name: "x", text: "a = [\"é\", b,\n  {c: \"ü\" / int}]\n"),
      CDDLSource(name: "y", text: "b = 1..2 ; é\n  c = \"ö\" .size 2"),
    ])
    var compiler = Compiler(ast, nodeLimit: 1_000)
    try compiler.collectRules()
    try compiler.checkNames()
    try compiler.lowerRules()
    #expect(compiler.spanNodes.count > 5)
    for (index, node) in compiler.spanNodes.enumerated() {
      #expect(compiler.program.spanTable[index] == compiler.ast.span(of: node))
    }
  }
}
