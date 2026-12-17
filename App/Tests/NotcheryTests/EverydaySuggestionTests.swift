import Core
import Foundation
import Testing
@testable import Notchery

/// Text that people copy each day, compared with the tools that the app suggests.
@Suite struct EverydaySuggestionTests {
    private let registry = ToolRegistry(tools: Modules.all.flatMap { $0.tools })
    private func names(_ text: String) -> [String] { registry.suggestions(for: .text(text)).map(\.name) }

    @Test(arguments: [
        "10 - 12", "2020 - 2024", "create user accounts", "drop type annotations", "drop index page", "create policy document", 
        "9:00 - 17:00", "Mon - Fri", "+1 (206) 555-0142", "1/2", "3/4 cup", "5 stars", "S01E02", "A4", "16:9", "1920x1080", "1920 x 1080", "1920 × 1080", "v2.0.1", "RFC 2119", "ISO 8601", "ES2022", "#123", "PR #42", "100%", "$19.99", "$5-$10", "20% off", "2x", "10x", "C++", "a + b", "f(x) = 2x + 1",
        "git commit -m \"fix\"", "npm i --save-dev x@1.2.3", "cd ~/x && ls -la", "ssh root@10.0.0.1", "192.168.0.1/24", "00:1A:2B:3C:4D:5E", "550e8400-e29b-41d4-a716-446655440000", "d41d8cd98f00b204e9800998ecf8427e", "sha256:abc", "user@example.com", "@handle", "~/Documents/a b.txt", "C:\\Users\\a", "x = 5", "x += 1", "let a = 1 + 2", "return a * 2;", "if (a > 0) { b(); }", "a[0]", "{}", "[]", "()", "{{ name }}", "${HOME}", "<b>hi</b>", "SELECT", "from here to there",
        "Dear team,\n\nPlease note: the office is closed.\n\nThanks,\nAnn", "To do:\n- call Bob\n- buy milk", "Name: Ann\nPhone: 555", "error: cannot find 'x' in scope", "warning: unused variable: x", "Re: your invoice", "https: //x", "key: value", "Total: 42", "Q: why?\nA: because",
        "line1\nline2", "a,b,c\n1,2,3", "a\tb\n1\t2", "| a | b |\n|---|---|\n| 1 | 2 |", "1. First\n2. Second", "* one\n* two", "- [ ] task\n- [x] done", "12 Dec 2026", "Dec 12", "3pm - 4pm", "2026-12-16T10:00:00Z", "Section 3 - 4", "pages 10 - 12", "4 x 100m", "5 km run", "6 in pizza",
    ]) func suggestsNothing(_ text: String) { #expect(names(text) == [], "\(text.debugDescription)") }

    @Test(arguments: [
        ("{\r\n  \"a\": 1\r\n}", "JSON formatter"), ("\u{FEFF}{\"a\": 1}", "JSON formatter"), ("name: app\r\nversion: 1.0\r\nitems:\r\n  - one\r\n  - two\r\n", "YAML to JSON"), ("SELECT *\r\nFROM users\r\nWHERE id = 1", "SQL formatter"),
        ("{\"a\":1}\n{\"a\":2}\n", "JSON formatter"), ("$12.50 * 4", "Calculator and percentages"), ("1024 * 1024", "Calculator and percentages"), ("(1+2)*3", "Calculator and percentages"), ("12.99+4.50+3.25", "Calculator and percentages"), ("72°F to °C", "Unit converter"), ("72°F in C", "Unit converter"), ("150 lbs in kg", "Unit converter"), ("5'11\" in cm", "Unit converter"), ("how much is 5 mi in km", "Unit converter"),
        ("2024-01-15 - 2024-03-01", "Days between dates and age"), ("https://example.com/a?b=c", "QR code generator"), ("select distinct a from b where c = 1", "SQL formatter"), ("update users u set name = 'x' where id = 1", "SQL formatter"), ("[{\"a\": 1}, {\"a\": 2}]", "JSON formatter"),
        ("version: '3'\nservices:\n  db:\n    image: postgres\n", "YAML to JSON"), ("- name: Install\n  run: npm ci\n- name: Test\n  run: npm test\n", "YAML to JSON"), ("SELECT a\nFROM b\nGO\n", "SQL formatter"), ("CREATE OR REPLACE VIEW v AS SELECT 1", "SQL formatter"), ("CREATE TABLE IF NOT EXISTS a.b (id INT)", "SQL formatter"),
    ]) func suggestsTheRightTool(_ text: String, _ tool: String) { #expect(names(text).first == tool, "\(text.debugDescription) gave \(names(text))") }

    /// The whole registry, as the home view calls it for each copy.
    @Test func unusualCopiesDoNotStopTheApp() async {
        await #expect(processExitsWith: .success) { _ = ToolRegistry(tools: Modules.all.flatMap { $0.tools }).suggestions(for: .text("EXPLAIN ANALYZE")) }
        await #expect(processExitsWith: .success) { _ = ToolRegistry(tools: Modules.all.flatMap { $0.tools }).suggestions(for: .text("1️⃣ Open the link 2️⃣ Sign in")) }
    }

    @Test func randomTextNeverCrashesASuggestion() throws {
        var generator = SystemRandomNumberGenerator()
        let parts = ["explain", "select", "with", "a", "as", "(", ")", "from", "insert", "into", "update", "set", "merge", "create", "drop", "table", "if", "exists", "alter", ";", ",", ".", "'", "\"", "{", "}", "[", "]", ":", "- ", "\n", "\r\n", "  ", "1", "0.5", "%", "of", "mi", "in", "km", "/", "*", "+", "-", "to", "2024-01-01", "http://", "é", "\u{301}", "\0", "\\", "#", "---", "|", "&x", "*x", "<<", "@", "$$", "--", "/*", "*/", "`", "truncate", "delete", "replace", "only", "recursive", "how", "many", "what", "is"]
        let log = ProcessInfo.processInfo.environment["RANK_LOG"].flatMap { FileHandle(forWritingAtPath: $0) }
        for _ in 0..<60_000 {
            let text = (0..<Int.random(in: 1...9, using: &generator)).map { _ in parts.randomElement(using: &generator)! }.joined(separator: Bool.random() ? " " : "")
            try log?.truncate(atOffset: 0); try log?.write(contentsOf: Data(text.utf8))
            _ = names(text)
        }
    }
}
