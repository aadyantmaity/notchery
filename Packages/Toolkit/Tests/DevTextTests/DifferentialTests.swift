import AppKit
import Core
import Foundation
import SQLite3
import SwiftUI
import Testing
@testable import DevText

// MARK: SQL against a real database

private let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

/// All results of a script as text, or the error. Binds 1 to all named parameters.
private func runSQL(_ sql: String) -> String {
    var database: OpaquePointer?
    sqlite3_open(":memory:", &database)
    defer { sqlite3_close(database) }
    sqlite3_exec(database, """
        create table t(a, b, c, d); insert into t values (1,2,'x  y','it''s'),(2,3,'from',null),(3,null,'SELECT -- no','a''b'),(4,1,'/* c */',5);
        create table u(a, e); insert into u values (1,'p'),(3,'q'),(4,'r');
        """, nil, nil, nil)
    var output = ""
    var rest = sql
    while !rest.allSatisfy(\.isWhitespace) {
        var statement: OpaquePointer?
        var next = ""
        let code = rest.withCString { start -> Int32 in
            var tail: UnsafePointer<CChar>?
            let code = sqlite3_prepare_v2(database, start, -1, &statement, &tail)
            next = tail.map { String(cString: $0) } ?? ""
            return code
        }
        guard code == SQLITE_OK else { return output + "ERROR" }
        rest = next
        guard let statement else { continue }
        for index in 1...max(1, sqlite3_bind_parameter_count(statement)) {
            if let name = sqlite3_bind_parameter_name(statement, index) { output += String(cString: name) + ";" }
            sqlite3_bind_int(statement, index, 1)
        }
        var count = 0
        while sqlite3_step(statement) == SQLITE_ROW, count < 500 {
            count += 1
            for column in 0..<sqlite3_column_count(statement) { output += (sqlite3_column_text(statement, column).map { String(cString: $0) } ?? "NULL") + "|" }
            output += "\n"
        }
        sqlite3_finalize(statement)
        output += "#"
    }
    return output
}

/// Random SQL that SQLite accepts, with strange but legal spaces, comments and quotes.
private struct SQLMaker {
    var g: SeededGenerator
    mutating func r(_ n: Int) -> Int { Int.random(in: 0..<n, using: &g) }
    mutating func pick(_ x: [String]) -> String { x.randomElement(using: &g)! }
    mutating func kw(_ s: String) -> String { pick([s, s.uppercased(), s.capitalized]) }
    mutating func gap() -> String { pick([" ", " ", " ", "  ", "\n", "\t", "\r\n", " /* a  from 'b */ ", " -- it's  \"x\n", "\n-- select\n", "/**/"]) }
    mutating func tight() -> String { pick(["", "", "", " ", "\n", " /*x*/ "]) }
    mutating func column() -> String { pick(["a", "b", "c", "d", "t.a", "t . b", "\"a\"", "`c`", "[d]", "t.\"c\""]) }
    mutating func literal() -> String { pick(["1", "2.5", ".5", "1e2", "'it''s'", "'a  b -- c'", "'/* x'", "'multi\n  line'", "x'41'", "null", "\'\'", "-1", "- -1", "'é  😀'", "'\\'", "0x1F"]) }
    mutating func expression(_ d: Int) -> String {
        if d <= 0 || r(3) == 0 { return r(2) == 0 ? column() : literal() }
        let (x, y) = (expression(d - 1), expression(d - 1))
        switch r(13) {
        case 0...2: return "(" + tight() + x + gap() + pick(["+", "-", "*", "/", "%", "||", "&", "|", "<<"]) + gap() + y + tight() + ")"
        case 3: return "(" + x + tight() + pick(["=", "<>", "<", ">=", "!=", "=="]) + gap() + y + ")"
        case 4: return kw("case") + gap() + kw("when") + gap() + x + gap() + kw("then") + gap() + y + gap() + (r(2) == 0 ? kw("when") + " a=1 " + kw("then") + " 3 " : "") + kw("else") + gap() + literal() + gap() + kw("end")
        case 5: return kw("case") + gap() + column() + gap() + kw("when") + gap() + literal() + gap() + kw("then") + gap() + y + gap() + kw("end")
        case 6: return "(" + x + gap() + kw("between") + gap() + literal() + gap() + kw("and") + gap() + y + ")"
        case 7: return "(" + x + gap() + pick([kw("and"), kw("or"), kw("is"), kw("is") + " " + kw("not")]) + gap() + y + ")"
        case 8: return "(" + x + gap() + kw("in") + tight() + "(" + tight() + y + tight() + "," + tight() + literal() + tight() + "))"
        case 9: return pick(["coalesce", "max", "min", "replace", "ifnull"]) + pick(["", " "]) + "(" + x + tight() + "," + gap() + (r(2) == 0 ? y : "c") + (r(9) == 0 ? ",1" : "") + ")"
        case 10: return "(" + kw("select") + gap() + x + gap() + kw("from") + gap() + "u " + kw("limit") + " 1)"
        case 11: return kw("cast") + tight() + "(" + x + gap() + kw("as") + gap() + "text)"
        default: return kw("exists") + tight() + "(" + kw("select") + gap() + "1" + gap() + kw("from") + " u " + kw("where") + gap() + "u.a=t.a)"
        }
    }
    mutating func select(_ d: Int) -> String {
        var s = kw("select") + gap() + pick(["", "", kw("distinct") + " ", kw("all") + " "])
        s += (0...r(3)).map { _ in expression(2) + pick(["", "", gap() + kw("as") + " z", " \"my  col\""]) }.joined(separator: tight() + "," + tight())
        s += gap() + kw("from") + gap() + "t" + gap()
        if r(2) == 0 { s += pick([kw("left") + gap(), kw("inner") + " ", kw("cross") + " ", ""]) + kw("join") + gap() + (d > 0 && r(2) == 0 ? "(" + tight() + "select a, e from u" + tight() + ")" : "u") + gap() + pick(["", "as "]) + "v" + gap() + kw("on") + gap() + "v.a=t.a" + gap() }
        if r(2) == 0 { s += kw("where") + gap() + expression(2) + gap() }
        if r(4) == 0 { s += kw("group") + gap() + kw("by") + gap() + "1" + gap() + pick(["", kw("having") + " count(*)>0" + gap()]) }
        if d > 0, r(5) == 0 { s = kw("with") + gap() + "w" + gap() + kw("as") + tight() + "(" + s + ")" + gap() + "select * from w" + gap() } else if r(2) == 0 { s += kw("order") + gap() + kw("by") + gap() + "1" + pick(["", " " + kw("desc")]) + gap() }
        if r(4) == 0 { s += kw("limit") + gap() + "3" + gap() + pick(["", kw("offset") + " 1"]) }
        return s
    }
}

@Test func formattedSQLGivesTheSameRows() {
    var maker = SQLMaker(g: SeededGenerator(seed: UInt64(ProcessInfo.processInfo.environment["SEED"] ?? "") ?? 11))
    var valid = 0, unstable: [String] = [], refused = 0
    for _ in 0..<6_000 {
        let sql = (0...maker.r(2)).map { _ in maker.select(1) }.joined(separator: maker.tight() + ";" + maker.tight())
        let before = runSQL(sql)
        if !before.contains("ERROR") { valid += 1 }
        for keywords in [SQLFormat.Keywords.upper, .keep] {
            guard let output = SQLFormat.layOut(sql, keywords: keywords) else { refused += 1; continue }
            if runSQL(output) != before { Issue.record("\(sql)\n=>\n\(output)"); return }
            if SQLFormat.format(output, keywords: keywords) != output { unstable.append(sql) }
        }
    }
    #expect(valid > 3_000, "most scripts must be correct SQL")
    #expect(refused < 120, "the formatter must not refuse correct SQL")
    #expect(unstable.count < 150, "a second format must not change the text")
    print("SQLFUZZ valid \(valid) refused \(refused) unstable \(unstable.count)")
    if let short = unstable.min(by: { $0.count < $1.count }) { print("UNSTABLE", short, "\n=>\n", SQLFormat.format(short, keywords: .upper), "\n=>\n", SQLFormat.format(SQLFormat.format(short, keywords: .upper), keywords: .upper)) }
}

/// SQLite knows the named parameters `:limit` and `@from`. The names after the signs are not keywords.
@Test(arguments: [
    "select a from t order by a limit :limit offset :offset", "select a from t where a between :from and :to", "select a from t where a >= @from", "select a from t where b = :order or a = :set", "select a from t where a = :where",
]) func keepsNamedParameters(_ sql: String) {
    let output = SQLFormat.format(sql, keywords: .upper)
    let before = runSQL(sql)
    #expect(!before.contains("ERROR"))
    #expect(runSQL(output) == before, "\(output)")
    #expect(SQLFormat.format(sql, keywords: .keep).contains(sql.split(separator: " ").first { $0.contains(":") || $0.contains("@") }!))
}

/// Placeholders of Python, JavaScript and shells. The names in them must keep their case and stay on one line.
@Test(arguments: [
    ("select * from t limit {limit} offset {offset}", "{limit}"), ("select * from t limit ${limit}", "${limit}"), ("select * from t where k = %(key)s limit %(limit)s", "%(limit)s"), ("select * from t where k = %(key)s", "%(key)s"),
]) func keepsPlaceholders(_ sql: String, _ placeholder: String) {
    let output = SQLFormat.format(sql, keywords: .upper)
    #expect(output.contains(placeholder), "\(output)")
}

/// These lines are commands only while they have their own line.
@Test(arguments: [
    ("select 1\nGO 5\nselect 2", "\nGO 5\n"), ("DELIMITER //\ncreate procedure p() begin select 1; end//\nDELIMITER ;\nselect 1", "\nDELIMITER ;\n"), ("DELIMITER //\ncreate procedure p() begin select 1; end//\nDELIMITER ;\nselect 1", "DELIMITER //\n"),
    (".headers on\n.mode csv\nselect a from t;", ".headers on\n.mode csv\n"),
]) func keepsClientCommandsOnTheirLine(_ sql: String, _ part: String) {
    let output = SQLFormat.format(sql, keywords: .keep)
    #expect(output.contains(part), "\(output)")
}

@Test func caseInAListKeepsItsIndent() {
    #expect(SQLFormat.format("select a, case when b then 1 when c then 2 else 3 end, d from t", keywords: .upper)
        == "SELECT\n  a,\n  CASE\n    WHEN b THEN 1\n    WHEN c THEN 2\n    ELSE 3\n  END,\n  d\nFROM t")
    let first = SQLFormat.format("select case when b then 1 when c then 2 else 3 end, d from t", keywords: .upper)
    #expect(first == "SELECT\n  CASE\n    WHEN b THEN 1\n    WHEN c THEN 2\n    ELSE 3\n  END,\n  d\nFROM t", "\(first)")
}

// MARK: Suggestions

@Test(arguments: ["explain analyze", "EXPLAIN VERBOSE", "explain explain"]) func explainAloneDoesNotCrash(_ text: String) async {
    switch text {
    case "explain analyze": await #expect(processExitsWith: .success) { _ = Detect.sql(.text("explain analyze")) }
    case "EXPLAIN VERBOSE": await #expect(processExitsWith: .success) { _ = Detect.sql(.text("EXPLAIN VERBOSE")) }
    default: await #expect(processExitsWith: .success) { _ = Detect.sql(.text("explain explain")) }
    }
}

@Test func windowsLineEndingsAreStillYAML() {
    let yaml = "name: app\nversion: 1.0\nitems:\n  - one\n  - two\n"
    #expect(Detect.yaml(.text(yaml)) >= 0.5)
    #expect(Detect.yaml(.text(yaml.replacing("\n", with: "\r\n"))) >= 0.5)
}

@Test(arguments: ["create user accounts", "drop type annotations", "create policy document", "drop index page", "create schema diagram"])
func shortNotesAreNotSQL(_ text: String) { #expect(Detect.sql(.text(text)) < 0.5) }

// MARK: YAML messages

@Test func explainsYAMLLikeItSaysItDoes() {
    func message(_ text: String) -> String { if case .failure(let m, _) = YAMLToJSON.result(text) { m } else { "valid" } }
    #expect(message(#"path: "C:\dir\x""#).contains(#"write \\ for a backslash"#), "\(message(#"path: "C:\dir\x""#))")
    #expect(!message(#"{"a": "\ud83d\ude00"}"#).contains("never closed"), "\(message(#"{"a": "\ud83d\ude00"}"#))")
    #expect(message("a: 1\r\nb:\r\n\tc: 2").contains("instead of tabs"), "\(message("a: 1\r\nb:\r\n\tc: 2"))")
}

// MARK: CSV

@Test func csvKeepsQuotesBeforeCombiningMarks() {
    guard case .success(let output, _) = JSONToCSV.result("[{\"a\": \"x\\\"\u{E31},y\", \"b\": 1}]") else { Issue.record("failed"); return }
    #expect(Array(output.utf8) == Array("a,b\r\n\"x\"\"\u{E31},y\",1".utf8))
}

@Test func csvKeepsRowsWithOnlyNull() {
    guard case .success(let output, _) = JSONToCSV.result(#"[{"a":1},{"a":null},{"a":2}]"#) else { Issue.record("failed"); return }
    #expect(!output.contains("\r\n\r\n"), "CSV readers such as Python's DictReader skip an empty line")
}

@Test func csvTellsAboutValuesItDrops() {
    guard case .success(let output, let note) = JSONToCSV.result(#"[{"a":1,"a":2}]"#) else { Issue.record("failed"); return }
    #expect(output.contains("1") || note.contains("twice"), "\(output) \(note)")
    guard case .success(let forms, _) = JSONToCSV.result("[{\"e\u{301}\":1,\"\u{e9}\":2}]") else { Issue.record("failed"); return }
    #expect(forms.contains("1"), "two different keys share a column: \(forms)")
}

// MARK: Diff

/// Builds the two texts again from the rows. Only hidden lines come from the input.
@Test func diffRowsRebuildBothTexts() {
    var g = SeededGenerator(seed: 5)
    let words = ["a", "b", "é", "e\u{301}", " ", "  ", "foo", "bar1", "👩‍👩‍👧", "\t", "\u{200D}", "(", "x", "", "\r", "🇳🇴", "\u{301}", "=", "\0", "שלום"]
    func texts(_ t: String) -> [[UInt8]] {
        var parts = Array(t.utf8).split(separator: 10, omittingEmptySubsequences: false).map(Array.init)
        let last = parts.removeLast()
        parts = parts.map { $0.last == 13 ? Array($0.dropLast()) : $0 }
        return last.isEmpty ? parts : parts + [last]
    }
    for round in 0..<20_000 {
        let pool = (0..<Int.random(in: 1...8, using: &g)).map { _ in (0..<Int.random(in: 0...5, using: &g)).map { _ in words.randomElement(using: &g)! }.joined() }
        func make() -> String { (0..<Int.random(in: 0...(round % 50 == 0 ? 120 : 15), using: &g)).map { _ in pool.randomElement(using: &g)! + (Int.random(in: 0...9, using: &g) == 0 ? "\r\n" : "\n") }.joined() + (Bool.random(using: &g) ? pool[0] : "") }
        let (old, new) = (make(), make())
        let output = Diff.compare(old, new)
        let (a, b) = (texts(old), texts(new))
        var (i, j, added, removed) = (0, 0, 0, 0)
        var good = true
        func check(_ line: Diff.Line, _ list: [[UInt8]], _ at: inout Int) {
            good = good && line.number == at + 1 && at < list.count && Array(line.pieces.map(\.text).joined().utf8) == list[at]
            at += 1
        }
        for row in output.rows {
            switch row {
            case .skipped(let n): for _ in 0..<n { good = good && i < a.count && j < b.count && a[i] == b[j]; i += 1; j += 1 }
            case .same(let x, let y): check(x, a, &i); check(y, b, &j); good = good && a[i - 1] == b[j - 1]
            case .changed(let x, let y):
                if let x { check(x, a, &i); removed += 1 }
                if let y { check(y, b, &j); added += 1 }
            }
            if !good { break }
        }
        let hasRows = !output.rows.isEmpty
        if !good || (hasRows && (i != a.count || j != b.count)) || (!hasRows && a != b) || added != output.added || removed != output.removed {
            Issue.record("\(old.debugDescription) -> \(new.debugDescription)"); return
        }
    }
}

/// A change after the visible part of a line must show.
@Test func showsAChangeInALongLine() {
    let start = String(repeating: "word ", count: 250)
    let rows = Diff.compare(start + "old", start + "new").rows
    guard case .changed(let old?, let new?)? = rows.first else { Issue.record("no row"); return }
    #expect(old.pieces != new.pieces || old.pieces.contains(where: \.isChanged), "The two lines look the same")
}

// MARK: Views

@MainActor private final class Box { var text = ""; init(_ text: String) { self.text = text } }
@MainActor @Observable private final class Model { var text: String; init(_ text: String) { self.text = text } }
private struct Harness: View {
    @Bindable var model: Model
    var body: some View { ConvertTool(title: "X", text: $model.text, mode: 0, convert: { text, _ in JSONFormat.result(text, mode: .pretty) }) { EmptyView() } }
}

@MainActor private func picture(_ host: NSView, _ name: String) -> Data {
    let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds)!
    host.cacheDisplay(in: host.bounds, to: rep)
    let data = rep.representation(using: .png, properties: [:])!
    if let folder = ProcessInfo.processInfo.environment["PICS"] { try? data.write(to: URL(filePath: folder + "/" + name + ".png")) }
    return data
}

/// "Clear" on a long result must give an empty tool, as a new tool.
@MainActor @Test func clearEmptiesALongResult() async throws {
    func host(_ model: Model) -> (NSWindow, NSHostingView<some View>) {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 360, height: 300), styleMask: .borderless, backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        let host = NSHostingView(rootView: Harness(model: model).frame(width: 336).frame(height: 300, alignment: .top).background(.black).environment(\.colorScheme, .dark))
        window.contentView = host
        return (window, host)
    }
    let json = "[" + Array(repeating: #"{"id":1,"name":"Ann"}"#, count: 6_000).joined(separator: ",") + "]"
    let model = Model(json), fresh = Model("")
    let (w1, long) = host(model), (w2, empty) = host(fresh)
    for _ in 0..<100 { long.layoutSubtreeIfNeeded(); empty.layoutSubtreeIfNeeded(); try await Task.sleep(for: .milliseconds(20)) }
    let before = picture(long, "long")
    model.text = ""   // The action of the Clear button.
    for _ in 0..<30 { long.layoutSubtreeIfNeeded(); try await Task.sleep(for: .milliseconds(20)) }
    let after = picture(long, "cleared"), expected = picture(empty, "fresh")
    #expect(after == expected, "The cleared tool does not look like an empty tool")
    #expect(after != before, "Clear changed nothing")
    _ = (w1, w2)
}

// MARK: Time

@Test(.timeLimit(.minutes(5))) func timeGrowsLinearly() {
    let clock = ContinuousClock()
    let makers: [(String, (Int) -> Void)] = [
        ("view with calls", { n in _ = SQLFormat.format("create view v as select " + (0..<n).map { "f(a\($0))" }.joined(separator: ", ") + " from t", keywords: .upper) }),
        ("comments first", { n in _ = SQLFormat.format(String(repeating: "/* x */\n", count: n) + "with a as (select 1) select 1", keywords: .upper) }),
        ("one long line", { n in _ = SQLFormat.format("select " + String(repeating: "case when a then 1 when b then 2 end + ", count: n) + "1", keywords: .upper) }),
        ("unclosed braces", { n in _ = SQLFormat.format(String(repeating: "{% $a$ [x 'y' ", count: n), keywords: .upper) }),
        ("wide csv", { n in _ = JSONToCSV.result("[{" + (0..<n).map { "\"k\($0)\":1" }.joined(separator: ",") + "}]") }),
        ("same csv names", { n in _ = JSONToCSV.result("[{" + (0..<n / 8).map { i in "\"" + String(repeating: "a.", count: 1) + "b\(i)\":1,\"a\":{\"b\(i)\":2}" }.joined(separator: ",") + "}]") }),
        ("yaml keys", { n in _ = YAMLToJSON.result((0..<n).map { "k\($0): v" }.joined(separator: "\n")) }),
        ("json error at the end", { n in _ = JSONFormat.result("[" + String(repeating: "{\"a\":1},\n", count: n) + "x", mode: .pretty) }),
        ("diff of similar lines", { n in _ = Diff.compare((0..<n).map { "a \($0 % 7) x \($0)" }.joined(separator: "\n"), (0..<n).map { "a \($0 % 5) x \($0 * 7 % n)" }.joined(separator: "\n")) }),
    ]
    for (name, work) in makers {
        let small = clock.measure { work(4_000) }, large = clock.measure { work(16_000) }
        print("GROWTH", name, small, large, large / small)
        #expect(large / small < 14, "\(name): four times the input, \(large / small) times the time")
    }
    // At 20,000 bytes the work runs on the main thread.
    for (name, a, b) in [("words", String(repeating: "a b c d ", count: 1_200), String(repeating: "b a d c ", count: 1_200)), ("lines", (0..<45).map { "\($0) " + String(repeating: "x\($0) y z ", count: 20) }.joined(separator: "\n"), (0..<45).map { "\($0 + 1) " + String(repeating: "y x\($0) z ", count: 20) }.joined(separator: "\n")), ("short", String(repeating: "a\nb\n", count: 2_400), String(repeating: "b\na\nc\n", count: 1_600))] {
        print("MAINDIFF", name, clock.measure { _ = Diff.compare(a, b) })
    }
}
