import Testing

@testable import CDDL

/// RFC 8610 Appendix B as replaced by RFC 9682 Appendix A, read as a PEG (RFC 8610 Appendix A): the productions,
/// the places where the PEG backtracks (design §5.2), DT-01 to DT-13 where they concern structure, and the spans of
/// syntax errors (design §7). Trees are written as ``dump(_:_:)`` renders them.
@Suite struct RFC8610GrammarTests {
  // MARK: Productions

  static let productions: [(String, String)] = [
    /// cddl = S *(rule S): no rules (RFC 9682 §3.1).
    ("", ""),
    /// cddl: S before, between and after rules; comments are S.
    ("\n  ; c\na = 1 ; c\n\nb = 2\n  ", "type a = 1\ntype b = 2"),
    /// rule: rules need no separator (RFC 8610 §3.11, DT-05).
    ("a=1 b=2 c=3", "type a = 1\ntype b = 2\ntype c = 3"),
    /// rule = typename [genericparm] S assignt S type.
    ("a = int", "type a = int"),
    /// genericparm = "<" S id S *("," S id S) ">".
    ("a< T , U > = [T, U]", "type a<T, U> = [T, U]"),
    /// assignt = "/=".
    ("a /= int", "type a /= int"),
    /// assigng = "//=": the right side is a grpent, with or without a key.
    ("g //= x: int h //= int", "group g //= x: int\ngroup h //= int"),
    /// rule = groupname … assigng S grpent, with "=" and a parenthesized group.
    ("g = (x: int, y: int)", "group g = (x: int, y: int)"),
    /// rule: an occurrence indicator cannot start a type, so the grpent alternative.
    ("g = ? x: int", "group g = 0*1 x: int"),
    /// rule: a parenthesized type stays a type rule (RFC 8610 Appendix C, `a = (b)`).
    ("a = (int)", "type a = paren(int)"),
    /// rule: a comma makes a group, which the type alternative cannot read.
    ("g = (int,)", "group g = (int)"),
    /// rule: `grpent = [occur S] groupname [genericarg]` is preempted by the type alternative.
    ("g = x", "type g = x"),
    /// typename = id: sockets (RFC 8610 §3.9).
    ("$s = int $$g = (x: int)", "type $s = int\ngroup $$g = (x: int)"),
    /// id = EALPHA *(*("-" / ".") (EALPHA / DIGIT)): dashes and dots inside, greedily.
    ("a-b.c--d..e_1 = A9", "type a-b.c--d..e_1 = A9"),
    /// id: a trailing dash or dot is not part of the name, so `a.. b` is a range.
    ("x = a.. b", "type x = (a .. b)"),
    /// genericarg = "<" S type1 S *("," S type1 S) ">": type1, so ranges and controls.
    ("a = b<1..2, tstr .size 3, (int / tstr)>", "type a = b<(1 .. 2), (tstr .size 3), paren((int / tstr))>"),
    /// type = type1 *(S "/" S type1), across lines.
    ("a = int\n  / tstr /nil", "type a = (int / tstr / nil)"),
    /// type1 = type2 [S (rangeop / ctlop) S type2]; rangeop = "..." / "..".
    ("a = 1..2 b = 1 ... 2 c = x .. y", "type a = (1 .. 2)\ntype b = (1 ... 2)\ntype c = (x .. y)"),
    /// ctlop = "." id: the control ends the number before it (design §5.1).
    ("a = 3.size 4 b = tstr .a.b-c 1", "type a = (3 .size 4)\ntype b = (tstr .a.b-c 1)"),
    /// type2 = value.
    ("a = [1, -2.5, \"t\", 'b', h'01']", "type a = [1, -2.5, \"t\", h'62', h'01']"),
    /// type2 = typename [genericarg].
    ("a = b<c<d>>", "type a = b<c<d>>"),
    /// type2 = "(" S type S ")".
    ("a = ( int / tstr )", "type a = paren((int / tstr))"),
    /// type2 = "{" S group S "}".
    ("a = { }", "type a = {}"),
    /// type2 = "[" S group S "]".
    ("a = [ int ]", "type a = [int]"),
    /// type2 = "~" S typename [genericarg].
    ("a = ~ b c = ~d<int>", "type a = ~b\ntype c = ~d<int>"),
    /// type2 = "&" S "(" S group S ")".
    ("a = & ( x: 1 // y: 2 )", "type a = &(x: 1 // y: 2)"),
    /// type2 = "&" S groupname [genericarg].
    ("a = & g b = &h<int>", "type a = &g\ntype b = &h<int>"),
    /// type2 = "#" "6" ["." head-number] "(" S type S ")".
    ("a = #6.32( tstr ) b = #6(any) c = #6.0x20(tstr)", "type a = #6.32(tstr)\ntype b = #6(any)\ntype c = #6.32(tstr)"),
    /// head-number = "<" type ">": a whole type (RFC 9682 §3.2), with no S after "<" or before ">".
    ("a = #6.<1 / 2>(tstr)", "type a = #6.<(1 / 2)>(tstr)"),
    /// type2 = "#" "7" ["." head-number].
    ("a = #7 b = #7.25 c = #7.<20..23>", "type a = #7\ntype b = #7.25\ntype c = #7.<(20 .. 23)>"),
    /// type2 = "#" DIGIT ["." uint], which DIGIT admits 8 and 9 to, and `#6` without a content falls to.
    ("a = [#0, #1.0, #2.0b101, #6, #6.32, #8, #9.1]", "type a = [#0, #1.0, #2.5, #6, #6.32, #8, #9.1]"),
    /// type2 = "#".
    ("a = #", "type a = #"),
    /// group = grpchoice *(S "//" S grpchoice); grpchoice = *(grpent optcom), which may be empty.
    ("a = [x // y, z //]", "type a = [x // y, z // ]"),
    /// optcom = S ["," S]: commas are optional and may trail.
    ("a = [x , y\n z,]", "type a = [x, y, z]"),
    /// grpent = [occur S] [memberkey S] type.
    ("a = {* tstr => int}", "type a = {0* tstr => int}"),
    /// grpent = [occur S] "(" S group S ")".
    ("a = [+ (x, y) (z)]", "type a = [1* (x, y), paren(z)]"),
    /// memberkey = type1 S ["^" S] "=>".
    ("a = {1..3 => int, \"k\" ^ => int, t ^=> int}", "type a = {(1 .. 3) => int, \"k\" ^=> int, t ^=> int}"),
    /// memberkey = bareword S ":".
    ("a = {x : int, $y: int}", "type a = {x: int, $y: int}"),
    /// memberkey = value S ":".
    ("a = {1: int, -1: int, 1.5: int, \"k\": int, h'00': int}", "type a = {1: int, -1: int, 1.5: int, \"k\": int, h'00': int}"),
    /// memberkey in an array: keys are grammar there too (RFC 8610 Appendix C).
    ("a = [x: int]", "type a = [x: int]"),
    /// occur = [uint] "*" [uint] / "+" / "?", with hexadecimal and binary bounds (DT-14).
    ("a = [? x, * x, + x, 2* x, *3 x, 0x2*0b11 x, 0*0 x]", "type a = [0*1 x, 0* x, 1* x, 2* x, 0*3 x, 2*3 x, 0*0 x]"),
    /// occur has no S inside: `* 3` is `*` and the type 3.
    ("a = [* 3 x]", "type a = [0* 3, x]"),
    /// uint = … / "0": the lone zero comes last, so `00` is two numbers and `0x` is 0 then x (DT-05).
    ("a = [00, 0x, 0b, 1a]", "type a = [0, 0, 0, x, 0, b, 1, a]"),
    /// COMMENT ends at LF, at CRLF, or at the end of the source (DT-03).
    ("a = 1 ; one\nb = 2 ; two\r\nc = 3 ; three", "type a = 1\ntype b = 2\ntype c = 3"),
    /// A module directive is a comment (design §3.2).
    (";# import rfc9052 as cose\na = 1", "type a = 1"),
    /// id: `$`, `$$`, `@` and `max..0` are names (DT-13).
    ("$ = 1 $$ = 2 @ = 3 max..0 = 4", "type $ = 1\ntype $$ = 2\ntype @ = 3\ntype max..0 = 4"),
    /// id: `min..max` is one name, so a range needs spaces (RFC 8610 §2.2.2.1).
    ("a = min..max b = min .. max", "type a = min..max\ntype b = (min .. max)"),
  ]

  @Test(arguments: productions)
  func parses(source: String, tree: String) {
    #expect(dumpCDDL(source) == tree)
  }

  // MARK: Where the PEG backtracks (design §5.2)

  static let pegPoints: [(String, String)] = [
    /// memberkey: a bare name before ":" is a bareword.
    ("a = {x: int}", "type a = {x: int}"),
    /// memberkey: the type1 before "=>" is read once and is the key.
    ("a = {x<int> => int}", "type a = {x<int> => int}"),
    /// memberkey: not a key, so the type1 starts the entry's type.
    ("a = {x / y}", "type a = {(x / y)}"),
    /// type2 against grpent: a cover of one plain entry is a parenthesized type, which may be an alternative.
    ("a = [(int) / tstr]", "type a = [(paren(int) / tstr)]"),
    /// As above, as a key, with a control.
    ("a = {(int) .size 1 => tstr}", "type a = {(paren(int) .size 1) => tstr}"),
    /// type2 against grpent: a key, a comma, an occurrence or two alternatives make the cover a group.
    ("a = [(x: int), (int,), (? int), (int // tstr)]", "type a = [(x: int), (int), (0*1 int), (int // tstr)]"),
    /// type2 against grpent: covers nest.
    ("a = [((int)), ((x: int))]", "type a = [paren(paren(int)), ((x: int))]"),
    /// type2: the tag alternative fails on a group, so `#6.5` stands alone and the group is the next entry.
    ("a = [#6.5(x: int), #6(int, tstr), #6.1()]", "type a = [#6.5, (x: int), #6, (int, tstr), #6.1, ()]"),
    /// As above, nested, and after a key.
    ("a = {k: #6.5(#6.5(x: int))}", "type a = {k: #6.5, (#6.5, (x: int))}"),
    /// type2: `#6.32 (tstr)` has S before "(", so it is `#6.32` and a parenthesized type.
    ("a = [#6.32 (tstr)]", "type a = [#6.32, paren(tstr)]"),
    /// rule: with an occurrence indicator, a group rule (DT-02).
    ("g = * x: int h = + int", "group g = 0* x: int\ngroup h = 1* int"),
    /// rule: a parenthesized group choice or an empty group is a grpent.
    ("g = (int // tstr) h = ()", "group g = (int // tstr)\ngroup h = ()"),
    /// occur = [uint] "*" [uint] starts only a grpent: after a key the number is the type, and "*" the next entry's.
    ("a = [x: 1* int]", "type a = [x: 1, 0* int]"),
    /// As above, after an occurrence, whose [uint] "*" is greedy, so the type is the number.
    ("a = [? 1*2 int, + 2* int]", "type a = [0*1 1, 0*2 int, 1* 2, 0* int]"),
    /// As above, after "=>", with hexadecimal and binary numbers.
    ("a = {\"k\" => 1*2 int, x: 0x1*0b1 int}", "type a = {\"k\" => 1, 0*2 int, x: 1, 0*1 int}"),
    /// As above, after "/", a range operator and a control operator.
    ("a = [int / 1*2 tstr, 1 .. 2*3 int, tstr .size 3*4 int]", "type a = [(int / 1), 0*2 tstr, (1 .. 2), 0*3 int, (tstr .size 3), 0*4 int]"),
    /// occur: uint has no "-", so `-0*2` is the number 0 and an occurrence.
    ("a = [-0*2 int]", "type a = [0, 0*2 int]"),
    /// As above, beyond 64 bits: a type, which lowering reports (DT-12), not an occurrence bound.
    ("a = [x: 18446744073709551616* int]", "type a = [x: outOfRange, 0* int]"),
  ]

  @Test(arguments: pegPoints)
  func resolvesLikeThePEG(source: String, tree: String) {
    #expect(dumpCDDL(source) == tree)
  }

  // MARK: Syntax errors and their spans (design §7)

  static let syntaxErrors: [(String, Range<Int>, Int, Int)] = [
    /// rule: the type alternative commits to `g = x`; the span is the entry (DT-02).
    ("g = x: int", 4..<10, 1, 5),
    /// As above, with "=>" (DT-02).
    ("b = 1\ng = 1 => int", 10..<18, 2, 5),
    /// rule: the type alternative commits to `g = 1`, so "*2" starts no rule; the span is the occurrence.
    ("g = 1*2 int", 5..<7, 1, 6),
    /// memberkey: only a bareword or a value before ":".
    ("a = {x<int>: int}", 11..<12, 1, 12),
    /// type1 takes one operator.
    ("a = 1..2..3", 8..<10, 1, 9),
    /// type2: a group where a type is needed; the span is the group.
    ("a = [int / (x: int)]", 11..<19, 1, 12),
    /// type2: after `#6.<t>` the content follows at once.
    ("a = #6.<1> (int)", 11..<12, 1, 12),
    /// head-number = "<" type ">": no S after "<" or before ">", unlike genericarg.
    ("a = #6.< 1>(tstr)", 9..<10, 1, 10), ("a = #6.<1 >(tstr)", 10..<11, 1, 11), ("a = #7.<\n1>", 9..<10, 2, 1),
    /// genericarg: no S before "<".
    ("a = b <int>", 6..<7, 1, 7),
    /// genericparm: no trailing comma.
    ("a<T,> = T", 4..<5, 1, 5),
    /// group: a closer is missing at the end of the source; columns count scalars, not bytes.
    ("a = [\"é\",\n  b", 14..<14, 2, 4),
    /// optcom is one comma.
    ("a = [x,,y]", 7..<8, 1, 8),
    /// A token that starts nothing.
    ("a = !", 4..<5, 1, 5),
    /// S: no HTAB (DT-10).
    ("a =\tint", 3..<4, 1, 4),
    /// CRLF: a CR only before an LF (DT-10).
    ("a = int\rb = 1", 7..<8, 1, 8),
    /// PCHAR: no DEL in a comment (DT-10).
    ("a = int ; \u{7F}", 10..<11, 1, 11),
    /// NONASCII: no C1 control, even in a comment (DT-10).
    ("; \u{85}", 2..<4, 1, 3),
    /// A byte order mark is not S, and gets its own message (DT-10).
    ("\u{FEFF}a = int", 0..<3, 1, 1),
    /// NONASCII: only in strings and comments.
    ("a = \u{E9}", 4..<6, 1, 5),
    /// The first error in source order, though a literal after it has no value or is unsupported (design §7).
    ("a = [ : ]\nb = h'0'", 6..<7, 1, 7), ("a = [ : ]\nb = [*18446744073709551616 int]", 6..<7, 1, 7),
    /// As above, with the hint of DT-02 before an escape that RFC 9682 dropped.
    ("a = x: int\nb = \"\\q\"", 4..<10, 1, 5),
  ]

  @Test(arguments: syntaxErrors)
  func reportsSyntaxErrorsWhereTheyAre(source: String, offsets: Range<Int>, line: Int, column: Int) throws {
    let diagnostic = try #require(syntaxDiagnostic(source))
    #expect(diagnostic.code == .syntax)
    #expect(diagnostic.span == CDDLSpan(source: "t", utf8Offsets: offsets, line: line, column: column), "\(diagnostic.message)")
  }

  @Test func theTypeRuleHintNamesTheRule() throws {
    let diagnostic = try #require(syntaxDiagnostic("key-group = x: int"))
    #expect(diagnostic.message.contains("key-group = (…)"))
  }

  @Test func aByteOrderMarkGetsItsOwnMessage() throws {
    let diagnostic = try #require(syntaxDiagnostic("\u{FEFF}a = int"))
    #expect(diagnostic.message.contains("byte order mark"))
  }

  @Test func theFoundTokenIsCutBetweenCharacters() throws {
    let diagnostic = try #require(syntaxDiagnostic("a = 1 \"" + String(repeating: "é", count: 50) + "\""))
    #expect(diagnostic.message == "Expected a rule name, found \"\"" + String(repeating: "é", count: 39) + "\"")
  }

  // MARK: Both oracles

  /// At least 60 inputs whose acceptance both oracles were asked about (design §10.3): Ruby `cddl` 0.12.14
  /// (`CDDL::Parser.new`, which only parses) and Rust `cddl` 0.10.7 (`compile-cddl`). A row notes where an oracle
  /// disagrees with RFC 9682 Appendix A read as a PEG.
  static let acceptance: [(String, Bool)] = [
    /// cddl: rules need no separator (RFC 8610 §3.11; DT-05).
    ("a = 1 b = 2", true),
    /// uint then id with nothing between (DT-05).
    ("a=1b=2", true),
    /// cddl = S *(rule S) (RFC 9682 §3.1).
    ("", true),
    /// cddl = S *(rule S) (RFC 9682 §3.1).
    ("; nothing here\n", true),
    /// COMMENT may end at the end of the source (DT-03).
    ("a = int ; no line break after this", true),
    /// module directives are comments (design §3.2).
    (";# import rfc9052\na = int\n", true),
    /// rule: the type alternative commits to g = x (DT-02).
    ("g = x: int", false),
    /// rule: the type alternative commits to g = 1 (DT-02).
    ("g = 1 => int", false),
    /// rule: ? cannot start a type, so grpent (DT-02).
    ("g = ? x: int\nstart = [g]", true),
    /// rule: ( group ) (DT-02).
    ("g = (x: int)\nstart = {g}", true),
    /// rule: the type alternative commits to g = 1.
    ("g = 1*2 int\nstart = [g]", false),
    /// rule, occur.
    ("g = * int\nstart = [g]", true),
    /// rule: + cannot start a type, so grpent.
    ("start = +1", true),
    /// rule: a parenthesized group choice is a grpent.
    ("start = (int // tstr)", true),
    /// rule: an empty group is a grpent.
    ("start = ()", true),
    /// rule: (int,) is a group, not a type.
    ("g = (int,)\nstart = [g]", true),
    /// type2: (int,) is no parenthesized type.
    ("start = [(int,) / tstr]", false),
    /// type2 = "(" S type S ")". Rust rejects it: it reads (int) as a group entry, which no / can follow.
    ("start = [(int) / tstr]", true),
    /// memberkey = type1 S ["^" S] "=>".
    ("start = {(int) => tstr}", true),
    /// grpent: a group takes no control.
    ("start = [(a: int, b: int) .size 3]", false),
    /// memberkey: only bareword or value before ":".
    ("start = {(x): int}\nx = 1", false),
    /// memberkey: a name with genericarg is no bareword.
    ("start = {x<int>: int}\nx<T> = T", false),
    /// memberkey: the key is a type1.
    ("start = {1 / 2 => int}", false),
    /// memberkey: type1 = type2 = ( type ).
    ("start = {(1 / 2) => int}", true),
    /// memberkey: a range is no bareword.
    ("start = {x .. y: int}\nx = 1\ny = 2", false),
    /// memberkey with ^.
    ("start = {\"a\" ^ => int, int ^=> tstr}", true),
    /// memberkey: ^ needs =>.
    ("start = {\"a\" ^ : int}", false),
    /// memberkey = value S ":". Rust rejects it: it takes no byte string literal as a key before ":".
    ("start = {1: int, -1: int, 1.5: int, \"a\": int, h'00': int, 'b': int}", true),
    /// bareword = id, and $ is EALPHA.
    ("start = {$x: int}", true),
    /// grpent: arrays take keys too (RFC 8610 App. C).
    ("start = [a: int]", true),
    /// grpent: a key's value is a type.
    ("start = [x: (a: int)]", false),
    /// type: each alternative is a type1.
    ("start = [int / (a: int)]", false),
    /// type2: the tag alternative fails, then #DIGIT [. uint] and a group entry.
    ("start = [#6.5(a: int)]", true),
    /// as above, with an empty group.
    ("start = [#6.5()]", true),
    /// as above, but a rule takes one grpent.
    ("start = #6.5(a: int)", false),
    /// #6.<t> has no fallback alternative. Rust accepts it.
    ("start = [#6.<1..5>(a: int)]", false),
    /// #6 ["." head-number] "(" S type S ")". Rust accepts it without the content.
    ("start = [#6.<1..5>]", false),
    /// #7 ["." head-number] (RFC 9682 §3.2).
    ("start = #7.<20..23>", true),
    /// head-number = "<" type ">": a full type.
    ("start = #6.<1 / 2>(tstr)", true),
    /// no S before ( in the tag form: #6 and (tstr) are two entries.
    ("start = [#6 (tstr)]", true),
    /// as above, at rule level. Rust accepts it: it allows S before the ( of a tag.
    ("start = #6 (tstr)", false),
    /// head-number = uint, hexadecimal.
    ("start = #6.0x20(tstr)", true),
    /// type2: "#" DIGIT ["." uint] and "#".
    ("start = [#0, #1.0, #2.0b101, #6, #6.32, #7, #7.25, #8, #]", true),
    /// genericarg.
    ("start = b<int>\nb<T> = [T]", true),
    /// genericarg: no S before <. Rust accepts it: it allows S before <.
    ("start = b <int>\nb<T> = [T]", false),
    /// genericarg: S inside.
    ("start = b< int , tstr >\nb<T, U> = [T, U]", true),
    /// genericparm: no S before <. Rust accepts it: it allows S before <.
    ("b <T> = [T]\nstart = b<int>", false),
    /// genericarg takes type1.
    ("start = b<int / tstr>\nb<T> = [T]", false),
    /// genericarg: >> is two tokens.
    ("start = b<b<int>>\nb<T> = [T]", true),
    /// genericparm has no trailing comma.
    ("b<T,> = [T]\nstart = b<int>", false),
    /// genericarg needs a type1.
    ("start = b<>\nb<T> = [T]", false),
    /// uint: "0x" needs a HEXDIG, so 0 then the name x (DT-05).
    ("start = [0x]", true),
    /// uint then id (DT-05).
    ("start = [1a]", true),
    /// ctlop after a number (design §5.1).
    ("start = 1.size 3", true),
    /// id: a.size is one name, so 3 is left over.
    ("start = a.size 3\na.size = 1", false),
    /// id: min..max is one name (RFC 8610 §2.2.2.1). Rust rejects it: its names stop at "..".
    ("start = min..max\nmin..max = 1", true),
    /// type1 takes one operator.
    ("start = 1..2..3", false),
    /// type1 takes one operator.
    ("start = tstr .size 3 .and tstr", false),
    /// grpent: occur needs a type after it.
    ("start = [1*2]", false),
    /// occur has no S inside: * then 3 then int.
    ("start = [* 3 int]", true),
    /// occur with hexadecimal and binary bounds (DT-14).
    ("start = [0x1*0b11 int]", true),
    /// optcom is one comma.
    ("start = [int,,int]", false),
    /// grpchoice starts with grpent.
    ("start = [,int]", false),
    /// optcom.
    ("start = [int,]", true),
    /// grpchoice may be empty.
    ("start = [// int]", true),
    /// grpchoice may be empty.
    ("start = [int //]", true),
    /// id: $, $$, @, max..0 (DT-13). Rust rejects it: it reads no $ or $$ alone as a name, and stops max..0 at "..".
    ("$ = int\n$$ = (x: int)\n@ = int\nmax..0 = int", true),
    /// int: - needs a digit.
    ("start = -x\nx = 1", false),
    /// uint: "0" is one digit, so 0 is left over.
    ("start = 00", false),
    /// uint: 0 then 0.
    ("start = [00]", true),
    /// number: a fraction needs a decimal int (DT-11). Ruby's parser accepts it, as the characters fit the grammar; here a literal without a value is a syntax error (design §5.1).
    ("start = 0x10.5", false),
    /// number: a fraction needs a decimal int (DT-11). Ruby's parser accepts it, as the characters fit the grammar; here a literal without a value is a syntax error (design §5.1).
    ("start = 0b1.1", false),
    /// number: an exponent needs a decimal int (DT-11). Ruby's parser accepts it, as the characters fit the grammar; here a literal without a value is a syntax error (design §5.1).
    ("start = 0b1e3", false),
    /// hexfloat needs p; then 0x1 with a decimal fraction (DT-11). Ruby's parser accepts it, as the characters fit the grammar; here a literal without a value is a syntax error (design §5.1).
    ("start = 0x1.8", false),
    /// hexfloat, case-insensitive (DT-01).
    ("start = [0x1.8p0, 0X1.8P0, 0x1p3, -0x1p-3]", true),
    /// hexfloat needs an exponent: 0x1 then the name p.
    ("start = [0x1p]", true),
    /// ABNF strings are case-insensitive (DT-01).
    ("start = [1E3, 0X1F, 0B101]", true),
    /// number: an incomplete exponent is not taken.
    ("start = [1.5e]", true),
    /// fraction needs a DIGIT: 1, then the control .e3 without a controller.
    ("start = 1.e3", false),
    /// bsqual is case-insensitive (DT-01).
    ("start = [H'00', B64'AA']", true),
    /// SESC has no \' (DT-06).
    ("start = \"\\'\"", false),
    /// SESC (DT-06).
    ("start = \"\\a\"", false),
    /// SESC (DT-06). Rust accepts it: it keeps the escapes of RFC 8610 that RFC 9682 §2.1.1 dropped.
    ("start = '\\x41'", false),
    /// BCHAR = ... / "\'". Rust rejects it: it has no \' escape (RFC 9682 §2.1.1).
    ("start = '\\''", true),
    /// hexchar = "{" ... "}".
    ("start = \"\\u{1F073}\\u{0}\\u{0000000041}\"", true),
    /// hexchar: {} needs a digit.
    ("start = \"\\u{}\"", false),
    /// hexscalar is at most 10FFFF. Rust accepts it: it does not check the value of a \u escape.
    ("start = \"\\u{110000}\"", false),
    /// hexscalar excludes surrogates. Rust accepts it: it does not check the value of a \u escape.
    ("start = \"\\u{D800}\"", false),
    /// hexchar: a high surrogate needs a low one. Rust accepts it: it does not check the value of a \u escape.
    ("start = \"\\uD800\"", false),
    /// hexchar: a low surrogate alone. Rust accepts it: it does not check the value of a \u escape.
    ("start = \"\\uDC73\"", false),
    /// hexchar = high-surrogate "\" %x75 low-surrogate.
    ("start = \"\\uD83C\\uDC73\"", true),
    /// SESC: %x75 is a lowercase u.
    ("start = \"\\U0041\"", false),
    /// an odd number of hex digits has no value (DT-08). Ruby's parser accepts it, as the characters fit BCHAR; the content has no value (design §5.1).
    ("start = h'0'", false),
    /// S between the nibbles (DT-08).
    ("start = h'0 1'", true),
    /// a comment may end at the closing quote (DT-04). Rust rejects it: its comment runs past the closing quote.
    ("start = h'00 ; c'", true),
    /// escapes come before the hex decoding (DT-07). Rust rejects it: it decodes no escapes in h'' (RFC 9682 App. B.2).
    ("start = h'\\u{34}1'", true),
    /// an apostrophe in a comment is \' (DT-07, RFC 9682 App. B.2). Rust rejects it: it decodes no escapes in h'' (RFC 9682 App. B.2).
    ("start = h'00 ; don\\'t\n'", true),
    /// a raw ' ends the literal (RFC 9682 App. B.2).
    ("start = h'00 ; don't\n'", false),
    /// b64 without padding (DT-09). Rust rejects it: it reads no b64'' literal.
    ("start = b64'AQ'", true),
    /// b64 with padding (DT-09). Rust rejects it: it reads no b64'' literal.
    ("start = b64'AQ=='", true),
    /// one base64 character is no byte (DT-09). Ruby's parser accepts it, as the characters fit BCHAR; the content has no value (design §5.1).
    ("start = b64'A'", false),
    /// either alphabet (DT-09).
    ("start = [b64'-_', b64'+/']", true),
    /// pad bits are not checked (DT-09). Rust rejects it: it reads no b64'' literal.
    ("start = b64'AR'", true),
    /// padding only at the end (DT-09). Ruby's parser accepts it, as the characters fit BCHAR; the content has no value (design §5.1).
    ("start = b64'A=Q='", false),
    /// WS has no HTAB (DT-10). Rust accepts it: it does not apply the character ranges of RFC 9682.
    ("start =\tint", false),
    /// CRLF = %x0A / %x0D.0A (DT-10). Rust accepts it: it does not apply the character ranges of RFC 9682.
    ("start = int\r", false),
    /// CRLF (DT-10).
    ("start = int\r\nb = 1\r\n", true),
    /// PCHAR excludes DEL (DT-10). Rust accepts it: it does not apply the character ranges of RFC 9682.
    ("start = int ; \u{7F}\n", false),
    /// NONASCII excludes C1 (DT-10). Rust accepts it: it does not apply the character ranges of RFC 9682.
    ("start = \"\u{85}\"", false),
    /// a leading U+FEFF is not S (DT-10).
    ("\u{FEFF}start = int", false),
    /// NONASCII includes U+FEFF.
    ("start = \"\u{FEFF}\"", true),
    /// NONASCII stops at U+10FFFD. Rust accepts it: it does not apply the character ranges of RFC 9682.
    ("start = \"\u{10FFFF}\"", false),
    /// SCHAR has no line break. Rust accepts it: it does not apply the character ranges of RFC 9682.
    ("start = \"a\nb\"", false),
    /// BCHAR = ... / CRLF.
    ("start = 'a\nb'", true),
    /// int = ["-"] uint has no bound (DT-12). Rust rejects it: its integers stop at 64 bits.
    ("start = 18446744073709551616", true),
    /// "~" S typename.
    ("start = ~(g)\ng = [int]", false),
    /// "&" S "(" S group S ")" and "&" S groupname [genericarg].
    ("start = &(a: 1 // b: 2) / &g / & g2<int>\ng = (c: 3)\ng2<T> = (d: T)", true),
    /// type1 = type2 [S ctlop S type2]. Ruby rejects it: its grammar puts the tag forms in type1, where no control can follow them.
    ("start = #6.32(tstr) .size 3", true),
    /// type = type1 *(S "/" S type1).
    ("a = b\n/ c\nb = 1\nc = 2", true),
    /// fraction, then ctlop.
    ("start = 1.5.size 3", true),
    /// the rule takes 1; * 2 is left over.
    ("start = 1 * 2", false),
    /// occur starts only a grpent: after a key, 1 is the type and * int the next entry.
    ("start = [x: 1* int]", true),
    /// as above, after an occurrence.
    ("start = [? 1*2 int]", true),
    /// as above, after "/".
    ("start = [int / 1*2 tstr]", true),
    /// as above, after a control operator.
    ("start = [tstr .size 3*4 int]", true),
    /// uint has no "-", so -0 then *2.
    ("start = [-0*2 int]", true),
    /// int = ["-"] uint has no bound (DT-12), and occur starts only a grpent. Rust rejects it: its integers stop at 64 bits.
    ("start = [x: 18446744073709551616* int]", true),
    /// head-number = "<" type ">" has no S. Rust accepts it: it allows S inside the angle brackets.
    ("start = #6.< 1>(tstr)", false),
    /// as above, before ">". Ruby accepts it: its type takes S after the last type1. Rust accepts it: it allows S inside the angle brackets.
    ("start = #6.<1 >(tstr)", false),
  ]

  @Test(arguments: acceptance)
  func acceptsWhatTheGrammarAccepts(source: String, accepted: Bool) {
    let diagnostic = syntaxDiagnostic(source)
    #expect((diagnostic == nil) == accepted, "\(diagnostic?.description ?? "accepted")")
    #expect(diagnostic == nil || diagnostic?.code == .syntax)
  }

  // MARK: Whole specifications

  /// RFC 8610 Appendix D, Figure 14: 40 type rules.
  @Test func thePreludeParses() {
    let ast = AST.prelude
    let rules = ast.rules.map { dump(ast, $0) }
    #expect(rules.count == 40)
    #expect(rules.first == "type any = #")
    #expect(rules.contains("type tdate = #6.0(tstr)"))
    #expect(rules.contains("type decfrac = #6.4([e10: int, m: integer])"))
    #expect(rules.contains("type cbor-any = #6.55799(any)"))
    #expect(rules.contains("type float = (float16-32 / float64)"))
    #expect(rules.last == "type undefined = #7.23")
  }

  @Test func theFixedFuzzSchemasParse() throws {
    let ast = try AST(parsing: fuzzFixedSources)
    #expect(ast.sources.map(\.name) == fuzzFixedSources.map(\.name))
    let names = Set(
      ast.rules.map { rule -> String in
        guard case .rule(let name, _, _) = ast.nodes[Int(rule)].kind else { return "" }
        return ast.names[Int(name)]
      }
    )
    #expect(names.isSuperset(of: ["start", "Claims_Set", "COSE_Sign1_Tagged", "Generic_Headers", "COSE_Key"]))
  }

  @Test func aRuleMaySpanTwoSources() throws {
    // CDDLSchema reads sources "in order, with a line break between each".
    let ast = try AST(parsing: [CDDLSource(name: "a", text: "a = int /"), CDDLSource(name: "b", text: "tstr b = 1")])
    #expect(ast.rules.map { dump(ast, $0) } == ["type a = (int / tstr)", "type b = 1"])
    // The rule's span stays in its first source and ends with it.
    #expect(ast.span(of: ast.rules[0]) == CDDLSpan(source: "a", utf8Offsets: 0..<9, line: 1, column: 1))
    #expect(ast.span(of: ast.rules[1]) == CDDLSpan(source: "b", utf8Offsets: 5..<10, line: 1, column: 6))
  }

  @Test func nodesKnowWhereTheyAre() throws {
    let ast = try parseCDDL("; é\nrule = [\n  \"é\": #6.1(int),\n]")
    let rule = ast.rules[0]
    #expect(ast.span(of: rule) == CDDLSpan(source: "t", utf8Offsets: 5..<34, line: 2, column: 1))
    let array = ast.children(rule).last!
    let entry = ast.children(ast.children(ast.children(array).first!).first!).first!
    #expect(ast.span(of: entry) == CDDLSpan(source: "t", utf8Offsets: 16..<31, line: 3, column: 3))
    let tag = ast.children(entry).last!
    #expect(ast.span(of: tag) == CDDLSpan(source: "t", utf8Offsets: 22..<31, line: 3, column: 8))
  }

  // MARK: Depth

  /// Schemas nested 100 000 levels deep, built once as globals as design §10.1 asks for deep inputs. Parsing uses no
  /// machine stack per level, and the flat arena frees without recursion when the test ends.
  static let deep: [(shape: String, source: String)] = {
    let depth = 100_000
    func nested(_ open: String, _ inner: String, _ close: String) -> String {
      "a = " + String(repeating: open, count: depth) + inner + String(repeating: close, count: depth)
    }
    return [
      ("array", nested("[", "int", "]")),
      ("map", nested("{x: ", "int", "}")),
      ("parenthesized", nested("(", "int", ")")),
      ("group", nested("[(", "x: int", ")]")),
      ("tag", nested("#6.1(", "int", ")")),
      ("name", nested("b<", "int", ">")),
      ("control", nested("int .size (", "1", ")")),
      ("split tag", nested("[#6.1(", "x: int", ")]")),
    ]
  }()

  /// The arguments are indices into `deep`, so the test log does not print the sources. Following the last child
  /// from the rule passes every level and ends at the innermost literal or name.
  @Test(arguments: deep.indices)
  func parsesDeepNesting(index: Int) throws {
    let (shape, source) = Self.deep[index]
    let ast = try parseCDDL(source)
    #expect(ast.rules.count == 1, "\(shape)")
    var node = ast.rules[0]
    var length = 0
    while let child = ast.children(node).last {
      node = child
      length += 1
    }
    #expect(length > 100_000, "\(shape)")
    #expect(dump(ast, node) == (shape == "control" ? "1" : "int"), "\(shape)")
  }
}
