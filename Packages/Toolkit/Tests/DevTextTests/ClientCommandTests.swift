import Core
import Foundation
import Testing
@testable import DevText

private func output(_ text: String) -> (text: String, note: String)? {
    if case .success(let output, let note) = SQLFormat.result(text, keywords: .upper) { (output, note) } else { nil }
}

/// The usual MySQL file. `$$` is the delimiter, thus it does not start a Postgres string.
@Test func aDollarDelimiterIsNotAQuote() {
    let script = "DELIMITER $$\nCREATE PROCEDURE p()\nBEGIN\n  SELECT 1;\nEND $$\nDELIMITER ;\nselect a, b from t where x = 1;"
    #expect(output(script) != nil, "\(SQLFormat.result(script, keywords: .upper))")
}

/// Commands between statements stay on their own lines, in sequence, and rows of COPY data do not change.
@Test func randomScriptsKeepTheirCommandsAndData() {
    var g = SystemSeeded(seed: 21)
    let statements = ["select a, b from t where x = 1", "select 'GO 5\nDELIMITER //\n.mode csv' as x", "insert into t values (1, 'it''s')", "select t\n.a from t", "select .5 + 1", "select go, delimiter from d", "/* x\nGO 2\n*/ select 1", "update t set a = 2 -- GO 3"]
    let commands = ["GO 5", "go 12", "DELIMITER //", "DELIMITER ;", "delimiter ;;", "DELIMITER |"]
    let dots = [".mode csv", ".headers on", ".import 'a b' t"]
    let comments = ["", "", "-- note\n", "/* GO 1 */\n", "-- .mode x\n"]
    let rows = ["1\tit's", "GO 5", ".mode csv", "DELIMITER //", "-- no", "a;b", "\\N\t  x  ", ""]
    var laidOut = 0
    for _ in 0..<20_000 {
        var script = "", expected: [String] = []
        for _ in 0..<Int.random(in: 1...5, using: &g) {
            script += comments.randomElement(using: &g)!
            switch Int.random(in: 0..<6, using: &g) {
            case 0: let c = commands.randomElement(using: &g)!; script += c + "\n"; expected.append(c)
            case 1: let c = dots.randomElement(using: &g)!; script += ";\n" + c + "\n"; expected.append(c)
            case 2:
                let data = (0..<Int.random(in: 0...4, using: &g)).map { _ in rows.randomElement(using: &g)! }.joined(separator: "\n")
                script += ";\ncopy t from stdin with\nDELIMITER '|';\n" + data + "\n\\.\n"
                if !data.isEmpty { expected.append(data + "\n\\.") }
            default: script += statements.randomElement(using: &g)! + ";\n"
            }
        }
        guard let result = output(script) else { Issue.record("refused \(script)"); return }
        if result.note.hasPrefix("Left") { continue }
        laidOut += 1
        var rest = ("\n" + result.text + "\n")[...]
        for part in expected {
            guard let found = rest.range(of: "\n" + part + "\n") else { Issue.record("lost \(part.debugDescription)\n\(script)\n=>\n\(result.text)"); return }
            rest = rest[rest.index(before: found.upperBound)...]
        }
        let plain = { (t: String) in t.lowercased().filter { !$0.isWhitespace } }
        if plain(script) != plain(result.text) { Issue.record("changed\n\(script)\n=>\n\(result.text)"); return }
    }
    print("SCRIPTS laid out", laidOut)
    #expect(laidOut > 15_000)
}

// MARK: CSV

/// A row with only an empty name looks like an empty line, and Python and others ignore it. Then a value becomes the header.
@Test func anEmptyColumnNameIsStillAHeader() {
    guard case .success(let text, _) = JSONToCSV.result(#"[{"": 1}, {"": 2}]"#) else { Issue.record("refused"); return }
    #expect(text == "\"\"\r\n1\r\n2", "\(text.debugDescription)")
}

/// All JSON readers give {"a": {"c": 2}}. The note about repeated keys must also show for objects.
@Test(arguments: [#"[{"a": {"b": 1}, "a": {"c": 2}}]"#, #"[{"a": {"b": 1}, "a": 2}]"#]) func repeatedKeysWithObjectsAreReported(_ json: String) {
    guard case .success(let text, let note) = JSONToCSV.result(json) else { Issue.record("refused"); return }
    #expect(note.contains("used twice"), "\(text.debugDescription) \(note)")
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["CSV_FUZZ"] != nil)) func writesCSVForPython() throws {
    let folder = URL(filePath: ProcessInfo.processInfo.environment["CSV_FUZZ"]!)
    var out = ""
    for line in try String(contentsOf: folder.appending(path: "in.jsonl"), encoding: .utf8).split(separator: "\n") {
        guard case .success(let text, _) = JSONToCSV.result(String(line)) else { out += "null\n"; continue }
        out += JSONValue.string(text).serialized(indent: nil) + "\n"
    }
    try out.write(to: folder.appending(path: "out.jsonl"), atomically: true, encoding: .utf8)
}

// MARK: Diff

/// The two forms of é are equal for Swift. A short line must still show in full.
@Test func aShortLineWithTwoFormsOfAnAccentShowsInFull() {
    let start = "name: first value of a normal line that is longer than sixty bytes, "
    let (old, new) = Diff.pieces(start + "caf\u{e9}", start + "cafe\u{301}")
    #expect(old.map(\.text).joined() == start + "café", "\(old.map(\.text).joined())")
    #expect(new.map(\.text).joined() == start + "café")
}

/// These 600 flags are below the limit of 1,000 characters, but above 4,000 bytes.
@Test func aCutLineHasAMark() {
    let shown = Diff.pieces(String(repeating: "🇳🇴", count: 600), "").0.map(\.text).joined()
    #expect(shown.count == 600 || shown.hasSuffix("…"), "\(shown.count) flags without a mark")
}

@Test func randomPiecesAreWholeCharacters() {
    var g = SystemSeeded(seed: 4)
    let parts = ["a", " ", "é", "ß", "漢", "😀", "\r", ",", "zz", "\u{0}", "🇳🇴"]
    for round in 0..<6_000 {
        func make(_ most: Int) -> String { (0..<Int.random(in: 0...most, using: &g)).map { _ in parts.randomElement(using: &g)! }.joined() }
        let most = round % 3 == 0 ? 4_000 : 120
        let head = round % 2 == 0 ? String(repeating: parts.randomElement(using: &g)!, count: Int.random(in: 0...most, using: &g)) : make(most)
        let a = head + make(4), b = round % 5 == 0 ? head : head + make(4) + (round % 7 == 0 ? make(1_500) : "")
        let (old, new) = Diff.pieces(a, b)
        for (pieces, line) in [(old, a), (new, b)] {
            let text = pieces.map(\.text).joined()
            if text.contains("\u{FFFD}") { Issue.record("broken character, round \(round)"); return }
            if text.count > Diff.maximumLineLength + 1 { Issue.record("too long \(text.count)"); return }
            let core = text.drop { $0 == "…" }.prefix { $0 != "…" }
            if !line.utf8.elementsEqual(core.utf8), line.range(of: String(core), options: .literal) == nil { Issue.record("not a part, round \(round)"); return }
            if a.utf8.count <= 4 * Diff.maximumLineLength, b.utf8.count <= 4 * Diff.maximumLineLength, a.count <= Diff.maximumLineLength, b.count <= Diff.maximumLineLength, text != line { Issue.record("short line is cut, round \(round)"); return }
        }
        if !a.utf8.elementsEqual(b.utf8), old.map(\.text) == new.map(\.text), old.map(\.isChanged) == new.map(\.isChanged) { Issue.record("no visible difference, round \(round) \(a.count) \(b.count)"); return }
    }
}

// MARK: Regex

/// Swift accepts spaces in a repeat count, also without (?x). With (?x) a space can also be before the count.
@Test(arguments: ["(?:(?:^){ 60000 }){ 60000 }", "(?:(?:^){1, 60000}){1, 60000}", "(?x)(?:(?:^) {60000}) {60000}"]) func repeatCountsWithSpacesCount(_ pattern: String) {
    #expect(throws: Never.self) { try Regex(pattern) }
    #expect(RegexRepeats.areTooMany(pattern))
}

/// Set REGEX_LOCK=1, because this leaves threads that use all of their processor time. Below the limit of the counts, one search must also end.
@Test(.enabled(if: ProcessInfo.processInfo.environment["REGEX_LOCK"] != nil)) func probeStuck() async {
    let text = String(repeating: "a", count: 50_000)
    for p in ["(?:(?:^){ 60000 }){ 60000 }", "(?:|a){4000000}", "(?:){9000000}", "(?:$|^|){3000000}"] {
        let runner = RegexRunner()
        let outcome = await runner.run(.init(pattern: p, flags: [], text: text))
        try? await Task.sleep(for: .seconds(20))
        print("STUCK", p, "\(outcome)".prefix(60), "threads after 20 s", runner.runningThreads)
    }
    let runner = RegexRunner()
    for _ in 0..<3 { _ = await runner.run(.init(pattern: "(?:(?:^){ 60000 }){ 60000 }", flags: [], text: "a")) }
    print("STUCK then a simple pattern gives", "\(await runner.run(.init(pattern: "a", flags: [], text: "a")))".prefix(60))
}

/// SplitMix64. Thus a failure occurs again in the next run.
private struct SystemSeeded: RandomNumberGenerator {
    var seed: UInt64
    mutating func next() -> UInt64 {
        seed &+= 0x9E37_79B9_7F4A_7C15
        var z = seed
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
