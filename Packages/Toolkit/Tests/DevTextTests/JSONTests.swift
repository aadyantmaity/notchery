import Core
import Testing
@testable import DevText

private func message(_ text: String) -> String {
    if case .failure(let message, let line) = JSONFormat.result(text, mode: .pretty) { "\(line ?? 0)|\(message)" } else { "valid" }
}

@Test func formatsAndMinifies() {
    let text = "{\"z\": 1.10, \"a\": 12345678901234567890123,\"m\": [1E+2, -0]}"
    #expect(JSONFormat.result(text, mode: .minify) == .success(#"{"z":1.10,"a":12345678901234567890123,"m":[1E+2,-0]}"#, note: "Valid JSON, 3 keys"))
    #expect(JSONFormat.result("[1]", mode: .pretty) == .success("[\n  1\n]", note: "Valid JSON, 1 item"))
    #expect(JSONFormat.result(" 5 ", mode: .pretty) == .success("5", note: "Valid JSON"))
    #expect(JSONFormat.result(#"{"a":1,"b":{"c":1,"c":2}}"#, mode: .minify) == .success(#"{"a":1,"b":{"c":1,"c":2}}"#, note: #"Valid JSON, 2 keys. "c" is used twice in one object"#))
}

@Test(arguments: [
    ("{\n  \"name\": \"x\",\n  \"timeout\": 30\n  \"retries\": 3\n}", #"4|Line 4, column 3: add a comma before "retries"."#),
    ("{\"a\": 1,\n}", "1|Line 1, column 8: remove this comma. Nothing comes after it."),
    ("[1,\n 2,\n]", "2|Line 2, column 3: remove this comma. Nothing comes after it."),
    ("{a: 1}", #"1|Line 1, column 2: put double quotes around the key "a"."#),
    ("{'a': 1}", "1|Line 1, column 2: use double quotes instead of single quotes."),
    (#"{"a": 'x'}"#, "1|Line 1, column 7: use double quotes instead of single quotes."),
    (#"{"a": True}"#, "1|Line 1, column 7: write true in lower case."),
    (#"{"a": None}"#, "1|Line 1, column 7: JSON has no None. Use null."),
    (#"{"a": hello}"#, #"1|Line 1, column 7: put double quotes around "hello"."#),
    (#"{"a": }"#, "1|Line 1, column 7: add the missing value before this }."),
    (#"{"a" 1}"#, "1|Line 1, column 6: add a colon after the key."),
    (#"{"a" = 1}"#, "1|Line 1, column 6: use a colon instead of =."),
    (#"{"a": [1, 2}"#, "1|Line 1, column 12: close the list with ] before this }."),
    (#"{"a": [1, 2"#, "1|Line 1, column 12: the text ends too early. Add ] } at the end."),
    (#"{"a":"#, "1|Line 1, column 6: the text ends before the value. Add it, then }."),
    (#"{"a": "b}"#, #"1|Line 1, column 7: this text has no closing "."#),
    (#"{"a": "say "hi" now"}"#, #"1|Line 1, column 13: add a backslash before quotes inside text, as in \"."#),
    ("{\"a\": \"b\nc\"}", "1|Line 1, column 9: close the text with \" before the line ends, or write \\n for a line break."),
    (#"{"a": 1} // x"#, "1|Line 1, column 10: JSON cannot have comments. Remove this one."),
    (#"{"a": 1}{"a": 2}"#, "1|Line 1, column 9: a second JSON value starts here. Put the values in [ ] with commas between them."),
    (#"{"a": 1}}"#, "1|Line 1, column 9: remove this extra }."),
    (#"{“a”: 1}"#, "1|Line 1, column 2: replace the curly quote “ with a straight \"."),
    (#"{"a": 012}"#, "1|Line 1, column 8: remove the 0 at the start of the number, or put it in double quotes."),
    (#"{"a": .5}"#, "1|Line 1, column 7: add a 0 before the decimal point."),
    (#"{"p": "C:\x"}"#, #"1|Line 1, column 11: write \\ for a backslash."#),
    (#"{"é😀": 1 "b": 2}"#, #"1|Line 1, column 10: add a comma before "b"."#),
    ("{\r\n\"a\": 1\r\n\"b\": 2}", #"3|Line 3, column 1: add a comma before "b"."#),
    ("  ", "1|Line 1, column 3: there is nothing here yet. Type or paste JSON."),
])
func saysHowToFixJSON(_ text: String, _ expected: String) { #expect(message(text) == expected) }

/// All incomplete or incorrect texts must give a message and never a crash.
@Test func explainsAnyDamage() {
    let text = Array(#"{"a": [1.5e3, true, null, "x\"y\u00e9é"], "b": {"c": -2}}"#.utf8)
    for index in text.indices {
        _ = message(String(decoding: text.prefix(index), as: UTF8.self))
        for replacement in #"{}[]",:'\/x0-. "#.utf8 {
            var changed = text
            changed[index] = replacement
            let result = message(String(decoding: changed, as: UTF8.self))
            #expect(result == "valid" || result.contains("Line 1, column"))
        }
    }
}

// MARK: CSV

private func csv(_ text: String) -> (String, String) {
    switch JSONToCSV.result(text) {
    case .success(let output, let note): (output, note)
    case .failure(let message, _): ("failed", message)
    }
}

@Test func flattensObjectsAndUnevenRows() {
    let (output, note) = csv(#"[{"id": 1, "who": {"name": "Ann", "at": {"city": "Oslo"}}}, {"id": 2.50, "x": null, "extra": true}, {}]"#)
    #expect(output == "id,who.name,who.at.city,x,extra\r\n1,Ann,Oslo,,\r\n2.50,,,,true\r\n,,,,")
    #expect(note == "3 rows, 5 columns")
}

@Test func quotesOnlyWhereNeeded() {
    let (output, _) = csv(#"[{"a,b": "x\"y", "c": "1\n2", "d": " s", "e": "", "f": "plain é", "g": "a\r"}]"#)
    #expect(output == "\"a,b\",c,d,e,f,g\r\n\"x\"\"y\",\"1\n2\",\" s\",\"\",plain é,\"a\r\"")
}

@Test func keepsListsInOneCellAndSaysSo() {
    let (output, note) = csv(#"[{"t": ["a", "b"], "n": [{"x": 1}], "o": {}}]"#)
    #expect(output == "t,n,o\r\n\"[\"\"a\"\",\"\"b\"\"]\",\"[{\"\"x\"\":1}]\",{}")
    #expect(note == "1 row, 3 columns. Lists inside a row stay in one cell, as JSON")
}

@Test func keepsColumnsWithTheSameNameApart() {
    #expect(csv(#"[{"a.b": 1, "a": {"b": 2}}]"#).0 == "a.b,a.b (2)\r\n1,2")
    #expect(csv(#"[{"value": 1}, 5]"#).0 == "value,value (2)\r\n1,\r\n,5")
}

@Test func findsTheRows() {
    #expect(csv(#"{"a": 1, "b": {"c": 2}}"#).0 == "a,b.c\r\n1,2")
    let wrapped = csv(#"{"total": 2, "items": [{"a": 1}, {"a": 2}]}"#)
    #expect(wrapped.0 == "a\r\n1\r\n2")
    #expect(wrapped.1 == #"From "items", leaving out "total". 2 rows, 1 column"#)
    #expect(csv("[1, \"x\"]").0 == "value\r\n1\r\nx")
    #expect(csv("[[1, 2], [3]]").0 == "1,2\r\n3,")
}

@Test(arguments: ["[]", "5", "[{}]", "[[]]", "{", "{}"])
func explainsWhyThereIsNoCSV(_ text: String) { #expect(csv(text).0 == "failed") }

@Test func refusesCSVThatWouldNotFitInMemory() {
    let text = "[" + (0..<5_000).map { #"{"k\#($0)": 1}"# }.joined(separator: ",") + "]"
    #expect(csv(text).0 == "failed")
}

@Test func listsWithOnlyNullStayRows() {
    guard case .success(let output, _) = JSONToCSV.result("[[1],[null],[2]]") else { Issue.record("failed"); return }
    #expect(output == "1\r\n\"\"\r\n2")
}
