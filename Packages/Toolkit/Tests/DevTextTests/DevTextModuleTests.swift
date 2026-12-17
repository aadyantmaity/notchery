import Core
import Foundation
import Testing
@testable import DevText

@Test func hasTheSixTools() {
    #expect(DevTextModule.tools.map(\.id) == ["json-formatter", "json-to-csv", "yaml-to-json", "sql-formatter", "diff-viewer", "regex-tester"])
    let json = DevTextModule.tools[0]
    #expect(json.name == "JSON formatter" && json.summary == "Tidy or find the error" && json.inputLabel == "JSON")
    #expect(DevTextModule.tools[1].name == "JSON to CSV" && DevTextModule.tools[1].summary == "Turn objects into rows")
}

private let registry = ToolRegistry(tools: DevTextModule.tools)
private func suggested(_ text: String) -> [String] { registry.suggestions(for: .text(text)).map(\.id) }

@Test(arguments: [
    #"{"a": 1}"#, #"  [{"a": 1}, {"b": [1, 2]}]"#, "{\n  \"a\": 1\n}\n", #"{"a": 1, "b": }"#, #"{"a": 1 "b": 2}"#, #"{"name": "x", 'y': 2}"#,
])
func suggestsJSONThenCSV(_ text: String) {
    let tools = suggested(text)
    #expect(tools.first == "json-formatter")
    #expect(tools.dropFirst().first == "json-to-csv")
}

@Test func suggestsOnlyTheFormatterForPlainLists() {
    #expect(suggested("[1, 2, 3]") == ["json-formatter"])
    #expect(suggested(#"["a", "b"]"#) == ["json-formatter"])
}

@Test(arguments: [
    "SELECT * FROM users", "select name from users", "select name from users;", "SELECT 1", "select count(*) from orders where total > 10",
    "SELECT u.id, u.name FROM users u LEFT JOIN orders o ON o.user_id = u.id WHERE u.age >= 18 ORDER BY u.name",
    "-- recent users\nselect id from users where created > now()", "WITH t AS (SELECT 1) SELECT * FROM t",
    "INSERT INTO users (name) VALUES ('Ann')", "insert into t values (1)", "UPDATE users SET name = 'Ann' WHERE id = 1",
    "DELETE FROM users WHERE id = 1", "CREATE TABLE users (id int primary key, name text not null)", "ALTER TABLE users ADD COLUMN age int",
    "DROP TABLE IF EXISTS users;", "create index on_name on users (name)", "EXPLAIN ANALYZE SELECT * FROM users",
    "(SELECT a FROM b) UNION (SELECT c FROM d)", "select a.id, b.x from a join b on a.id = b.id",
])
func suggestsSQL(_ text: String) { #expect(suggested(text).first == "sql-formatter") }

@Test(arguments: [
    "name: app\nversion: 1.0", "apiVersion: v1\nkind: Pod\nmetadata:\n  name: web\n  labels:\n    app: web",
    "services:\n  web:\n    image: nginx\n    ports:\n      - \"80:80\"", "---\ntitle: x\n", "- name: a\n  size: 1\n- name: b\n  size: 2",
    "# settings\ndebug: true\nlevel: 3\n", "on:\n  push:\n    branches: [main]\njobs:\n  build:\n    runs-on: macos\n    steps:\n      - run: |\n          echo hi; exit\n          make {x}\n",
    "base: &b\n  x: 1\nother:\n  <<: *b\n", "Resources:\n  Bucket:\n    Type: AWS::S3::Bucket\n",
])
func suggestsYAML(_ text: String) { #expect(suggested(text).first == "yaml-to-json") }

@Test(arguments: [
    "", "hello", "select", "Select", "update", "JSON", "null", "true", "42", "3.14", "-7", "1700000000", "\"quoted\"", "https://example.com/a?b=c&d=e", "localhost:8080",
    "#ff8800", "SGVsbG8gd29ybGQ=", "eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiIxIn0.abc", "2024-01-31T10:00:00Z", "12:30", "a@b.co",
    "The quick brown fox jumps over the lazy dog.", "Select the best option from the menu.", "Select an item from the list, then press OK",
    "Select files from folder", "select your seats from the map", "Update the docs and set a reminder", "Update users and set goals = fun", "Delete from the list anything old",
    "Delete from cart", "Insert into the slot", "Create table reservations for Friday", "Create user accounts for everyone", "Drop table seven off at noon", "With love, from us",
    "With time, as (they say), comes wisdom", "Explain the plan", "Alter the dress", "Merge into the left lane", "Truncate it", "Replace into nothing",
    "Note: buy milk", "Note: buy milk\nTodo: call Ann", "Name: Ann\nAge: 30\nCity: Oslo", "note: buy milk", "Ann: hi there\nBob: hello, you",
    "Shopping:\n- milk\n- eggs", "- milk\n- eggs\n- bread", "- Monday: gym\n- Tuesday: rest", "Dear Ann,\n\nThanks: it was great.\n\nBob",
    "Meeting notes: agenda\n  we spoke about things", "From: a@b.co\nTo: c@d.co\nSubject: Hi", "[1]", "[ ] task", "[x] done", "[link](https://a.b)", "[ERROR] it broke", "[section]\nkey=value",
    "{ hello }", "{}x", "[weak self] in", "[\"a\": 1]",
    "func a() {\n  return 1\n}", "def f(x):\n    return x\n", "if x:\n    y = 1\nelse:\n    y = 2", "class Foo:\n    pass\n", "const a = { b: 1, c: 2 };",
    "const q = \"SELECT * FROM users\"", "interface A {\n  name: string;\n  age: number;\n}", "body {\n  color: red;\n  margin: 0;\n}", "color: red;\nmargin: 0;",
    "a: 1,\nb: 2,", "name: 'x',\nage: 3,", "with open(path) as f:\n    print(f)", "switch x {\ncase 1:\n  break\ndefault:\n  break\n}", "case a:\ncase b:\n  return 1",
    "import Foundation\nlet x: Int = 1", "<div class=\"a\">hi</div>", "for i in range(3):\n    print(i)", "all: build\n\tgcc x.c", "SELECT", "echo hi | grep x", "#!/bin/sh\nset -e\n",
    "# Title\n\nSome text: here\n\n- one\n- two", "---\n\nSome text\n\n---", "Error: it broke\n    at f (a.js:1:2)\n    at g (a.js:3:4)", "12:30:01 info: started\n12:30:02 info: ready",
    "type User {\n  id: ID!\n  name: String\n}", "var items = list.Where(x => x.A).Select(x => x.B);", "from x import y", "git: 'status' is fine", "Delete from users where possible",
])
func suggestsNothingOdd(_ text: String) {
    for tool in DevTextModule.tools { #expect(tool.match(.text(text)) < 0.5, "\(tool.id): \(text)") }
}

@Test func ignoresFilesAndNothing() {
    for tool in DevTextModule.tools {
        #expect(tool.match(.none) == 0)
        #expect(tool.match(.files([URL(filePath: "/a.json")])) == 0)
    }
}

@Test func recognizesHugeTextQuickly() {
    let object = #"{"id": 12345, "name": "Ann \"x\" é", "tags": ["a", "b"], "ok": true}"#
    let json = "[" + Array(repeating: object, count: 140_000).joined(separator: ",\n") + "]"
    let yaml = "items:\n" + String(repeating: "  - name: abc\n    size: 12\n", count: 380_000)
    let sql = "INSERT INTO t (a, b) VALUES\n" + String(repeating: "  ('it''s', 12),\n", count: 600_000) + "('x', 1);"
    let prose = String(repeating: "The quick brown fox jumps over the lazy dog. ", count: 230_000)
    for text in [json, yaml, sql, prose] { #expect(text.utf8.count > 9_000_000) }
    let clock = ContinuousClock()
    var first: [String?] = []
    let time = clock.measure { for text in [json, yaml, sql, prose] { first.append(suggested(text).first) } }
    #expect(first == ["json-formatter", "yaml-to-json", "sql-formatter", nil])
    #expect(suggested(json).dropFirst().first == "json-to-csv")
    #expect(time < .seconds(8), "\(time)")
    // Text from the clipboard can be an NSString.
    let bridged = NSString(string: json) as String
    #expect(suggested(bridged).first == "json-formatter")
}

/// At all positions of the limit, incomplete JSON is still JSON.
@Test func recognizesJSONCutAnywhere() {
    let bytes = Array(#"{"a": [1.5e3, true, null, "x\"y\u00e9é"], "b": {"c": -2, "d": []}, "e": "f"}"#.utf8)
    for length in 5..<bytes.count {
        #expect(JSONLook(Array(bytes.prefix(length)), isCut: true).score > 0.9, "\(length)")
    }
}

@MainActor @Test func olderResultsNeverReplaceNewerOnes() async throws {
    let latest = LatestResult<Int>()
    for number in 1...20 {
        latest.update(immediately: false) {
            Thread.sleep(forTimeInterval: number == 1 ? 0.2 : 0.01)
            return number
        }
        #expect(latest.value == nil && latest.isWorking)
        if number == 1 { try await Task.sleep(for: .milliseconds(50)) }
    }
    while latest.isWorking { try await Task.sleep(for: .milliseconds(5)) }
    #expect(latest.value == 20)

    latest.update(immediately: false) { Thread.sleep(forTimeInterval: 0.1); return 21 }
    try await Task.sleep(for: .milliseconds(20))
    latest.update(immediately: true) { 22 }
    try await Task.sleep(for: .milliseconds(250))
    #expect(latest.value == 22 && !latest.isWorking)
}

@Test func excerptsKeepTheProblemInView() {
    let text = (1...50_000).map { "line \($0)" }.joined(separator: "\n")
    #expect(TextLimit.excerpt(of: text, line: 40_000) == "line 39998\nline 39999\nline 40000\nline 40001\nline 40002")
    #expect(TextLimit.excerpt(of: "a\nb", line: 1) == "a\nb")
    #expect(TextLimit.preview(of: text).utf8.count < 9_000)
}
