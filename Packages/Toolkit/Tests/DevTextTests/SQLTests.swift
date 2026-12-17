import Core
import Foundation
import Testing
@testable import DevText

private func format(_ sql: String) -> String { SQLFormat.format(sql, keywords: .upper) }

@Test func laysOutQueries() {
    #expect(format("select id, name from users u left join orders o on o.user_id=u.id and o.x between 1 and 2 where a = 1 and b in (1,2 , 3) or c is not distinct from d group by id, name having count(*)>1 order by name desc limit 10;select 1") == """
    SELECT
      id,
      name
    FROM users u
    LEFT JOIN orders o ON o.user_id = u.id
      AND o.x BETWEEN 1 AND 2
    WHERE a = 1
      AND b IN (1, 2, 3)
      OR c IS NOT DISTINCT FROM d
    GROUP BY id, name
    HAVING count(*)>1
    ORDER BY name DESC
    LIMIT 10;

    SELECT 1
    """)
}

@Test func laysOutSubqueriesAndOtherStatements() {
    #expect(format("with t as (select a, b from x where y = (select max(z) from w)), u as (select 1) select * from t") == """
    WITH t AS (
      SELECT
        a,
        b
      FROM x
      WHERE y = (
        SELECT max(z)
        FROM w
      )
    ),
    u AS (
      SELECT 1
    )
    SELECT *
    FROM t
    """)
    #expect(format("create table t (id int primary key, price numeric(10, 2) default 0, foreign key (x) references y (z) on delete set null)") == """
    CREATE TABLE t (
      id int PRIMARY KEY,
      price numeric(10, 2) DEFAULT 0,
      FOREIGN KEY (x) REFERENCES y (z) ON DELETE SET NULL
    )
    """)
    #expect(format("insert into t (a, b) values (1, 2), (3, 4) on conflict (a) do update set b = 1, c = 2") == """
    INSERT INTO t (a, b)
    VALUES (1, 2),
      (3, 4)
    ON CONFLICT (a) DO UPDATE SET b = 1, c = 2
    """)
    #expect(format("update t set a = 1 where b = 2") == "UPDATE t\nSET a = 1\nWHERE b = 2")
    #expect(format("select case when a then 1 when b then 2 else 3 end as x from t") == "SELECT CASE\n  WHEN a THEN 1\n  WHEN b THEN 2\n  ELSE 3\nEND AS x\nFROM t")
}

@Test func leavesOtherStatementsOnOneLine() {
    for sql in ["GRANT SELECT, INSERT ON t TO bob", "CREATE POLICY p ON t FOR SELECT USING (a = 1)", "WHEN NOT MATCHED THEN INSERT (a) VALUES (s.a)"] {
        #expect(format(sql) == sql)
    }
}

@Test func keepsTheCaseOfNamesAndOfEverythingIfAsked() {
    #expect(format("select t.order, date, user from t") == "SELECT\n  t.order,\n  date,\n  user\nFROM t")
    #expect(SQLFormat.format("Select a From b", keywords: .keep) == "Select a\nFrom b")
}

@Test func keepsCommentsWhereTheyWere() {
    #expect(format("select a, -- first,  one\n b /* x  'y */ from t -- end") == "SELECT\n  a, -- first,  one\n  b /* x  'y */\nFROM t -- end")
}

/// Text that must keep all of its bytes.
private let protected = [
    "'a  b'", "'it''s  from  x'", "'C:\\dir  x'", "'a -- b  c'", "'a /* b  '", "\"my  col,select\"", "`my  from`", "[my  from]", "[it's  x]", "$$ a  'b  $$", "$fn$ select  1 $$ x  $fn$",
    "E'it\\'s  x'", "N'a  b'", "q'[it's  from]'", "/* a  /* b  */ c  */", "/* it's  */", "{{ ref('a  b') }}", "{% if  x %}", "'multi\n   line  select'", "'é  😀'", "U&'\\0061  b'", "'''x  y'''",
]

@Test(arguments: protected)
func neverTouchesProtectedText(_ text: String) {
    for sql in ["select \(text) from t where a=1", "select a,\(text),b from  t", "\(text)", "select f( \(text) )from t;select  \(text)", "select a -- it's  x\n, \(text)\nfrom t"] {
        let output = format(sql)
        #expect(output.utf8.count > 0 && output.contains(text), "\(output)")
    }
}

/// Compares without the lexer. Only spaces and the case of letters can be different.
private func squeezed(_ text: String) -> [UInt8] { text.lowercased().utf8.filter { !SQLLexer.isSpace($0) } }

private func expectSameTokens(_ sql: String) {
    let output = SQLFormat.format(sql, keywords: .upper)
    let (a, b) = (Array(sql.utf8), Array(output.utf8))
    let (before, after) = (SQLLexer.tokens(of: a).tokens, SQLLexer.tokens(of: b).tokens)
    #expect(SQLFormat.isSame(a, before, b, after), "\(sql)\n=>\n\(output)")
    #expect(squeezed(sql) == squeezed(output), "\(sql)")
    // Strings, names and comments have the same bytes and the same case.
    func fixed(_ bytes: [UInt8], _ tokens: [SQLToken]) -> [[UInt8]] { tokens.filter { $0.kind != .word && $0.kind != .symbol }.map { Array(bytes[$0.range]) } }
    #expect(fixed(a, before) == fixed(b, after))
}

@Test(arguments: [
    "select 'abc", "select \"abc  d", "select /* a  b", "select $$ a  b", "select `x  y", "select [a  b", "select 'a\\'  b", "select 'it\\'s  ok' from  t", "select 'C:\\' , 'b  c'", "select 'a\\'  b', 'c\\'  d'",
    "select '''a  ' , 'b  '''", "select \"\"\"a \"b  c\" d\"\"\"", "select 1 - -1, 1--1\n, 2", "select a#>'{x}' # note  it's\n from t", "select * from #tmp  x", "select a - - b", "select $1, $2::text", "select '{a}'::int[ ]",
    "select 'a'\n  'b'", "select a[1], b[ 'x  y' ], ARRAY['a  b',  'c']", "copy t (a) from stdin;\n1\tit's  x\n2\ty\n\\.\nselect  1", "go\nselect  1\ngo\n", "\\c db  x\nselect  1", "select 1;;;", ")) ((", "end case when", ";", "from", "",
    "{{ a", "{% x", "select q'[abc", "select E'a\\\\'  , 'b'", "/* a /* b */  select  'x  y'", "$a$ $b$  $a$ x", "select 1..2, .5, 1.e5, 0x1F", "-- only", "--", "/", "*/", "select`a`from`b`", "select a/*x*/+/*y*/b", "a\r\nb -- c\r\nd",
])
func keepsTokensOfOddInput(_ sql: String) { expectSameTokens(sql) }

@Test func keepsTokensOfRandomInput() {
    let parts = protected + [
        "select", "from", "where", "and", "between", "case", "when", "else", "end", "insert into", "values", "update", "set", "create table", "as", "with", "union all", "join", "left", "on", "order by",
        "t.a", "x", "1", "2.5e-3", "(", ")", "(", ")", ",", ",", ";", ".", "=", "<", "-", "--", "- -", "*", "/", "/*", "*/", "||", "::", "->>", "#", "#t", "@v", ":p", "'", "\"", "`", "[", "]", "$$", "$a$", "\\", "\\'", "''", "'''", "\"\"\"",
        "{{", "}}", "go", "stdin;\n", "copy a from stdin;\n", "\\.", "é", "\u{A0}", "\n", "\n", "\t", "\r\n", "  ",
    ]
    var generator = SeededGenerator(seed: 42)
    var gaveUp: [String] = []
    for _ in 0..<6_000 {
        let count = Int.random(in: 1...14, using: &generator)
        let sql = (0..<count).map { _ in parts.randomElement(using: &generator)! + ["", " ", " ", "\n"].randomElement(using: &generator)! }.joined()
        expectSameTokens(sql)
        if SQLFormat.layOut(sql, keywords: .upper) == nil { gaveUp.append(sql) }
    }
    // It is safe to return the input without changes. But this must be the last option, also for incorrect text.
    #expect(gaveUp.count < 60, "\(gaveUp.count): \(gaveUp.sorted { $0.count < $1.count }.prefix(12))")
}

@Test func laysOutAroundProtectedText() {
    for sql in protected.map({ "select  \($0)  from  t" }) { #expect(SQLFormat.layOut(sql, keywords: .upper) != nil, "\(sql)") }
}

@Test func formattingTwiceChangesNothing() {
    for sql in ["select a,b from t where x=1 and y=2", "create table t (a int, b int)", "with a as (select 1) select * from a -- x\n;select 2", "insert into t values (1,2),(3,4)"] {
        #expect(format(format(sql)) == format(sql))
    }
}

@Test func reportsUnclosedAndUnclearQuotes() {
    #expect(SQLFormat.result("select 1,\n  'abc", keywords: .upper) == .failure("Line 2, column 3: this quote is never closed.", line: 2))
    #expect(SQLFormat.result("select /* x", keywords: .upper) == .failure("Line 1, column 8: this comment is never closed. Add */.", line: 1))
    guard case .success(let output, let note) = SQLFormat.result("select  1,\n'a\\'  b', 'c\\'  d'", keywords: .upper) else { Issue.record("failed"); return }
    #expect(output.hasSuffix("'a\\'  b', 'c\\'  d'"))
    #expect(note.contains("Left as it was from line 2"))
    #expect(SQLFormat.result("select 1; select 2", keywords: .upper) == .success("SELECT 1;\n\nSELECT 2", note: "2 statements"))
}

@Test(.timeLimit(.minutes(1))) func staysLinearOnHostileInput() {
    for text in [String(repeating: "{{ ", count: 60_000), String(repeating: "q'[ ", count: 60_000), String(repeating: "[", count: 60_000), String(repeating: "/* ", count: 60_000), String(repeating: "(select ", count: 5_000), String(repeating: "$a", count: 60_000)] {
        _ = format(text)
    }
}

struct SeededGenerator: RandomNumberGenerator {
    var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

/// `DELIMITER ',';` is a part of COPY in Postgres. It is not the DELIMITER command of MySQL.
@Test func copyWithADelimiterKeepsItsData() {
    let sql = "COPY t FROM stdin\nDELIMITER ',';\n1,a  b\n2,  c\n\\."
    for keywords in [SQLFormat.Keywords.upper, .keep] { #expect(SQLFormat.format(sql, keywords: keywords).contains("1,a  b\n2,  c\n\\.")) }
}

@Test func clientCommandsAfterACommentKeepTheirLines() {
    #expect(SQLFormat.format("-- setup\n.headers on\n.mode csv\nselect 1;", keywords: .keep).contains(".headers on\n.mode csv\n"))
}
