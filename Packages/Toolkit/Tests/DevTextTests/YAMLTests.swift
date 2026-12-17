import Core
import Foundation
import Testing
import Yams
@testable import DevText

private func convert(_ yaml: String) throws -> String { try YAMLToJSON.convert(yaml).value.serialized(indent: nil) }
private func failure(_ yaml: String) async -> String {
    let result = await onWorkerThread { YAMLToJSON.result(yaml) }
    if case .failure(let message, let line) = result { return "\(line ?? 0)|\(message)" }
    return "valid"
}

@Test func keepsOrderAndDigits() throws {
    #expect(try convert("z: 1.10\na: 12345678901234567890123\nm: [1e3, -0, 'x', \"1\"]") == #"{"z":1.10,"a":12345678901234567890123,"m":[1e3,-0,"x","1"]}"#)
}

@Test(arguments: [
    ("yes", #""yes""#), ("NO", #""NO""#), ("on", #""on""#), ("true", "true"), ("False", "false"), ("~", "null"), ("null", "null"),
    ("0123", #""0123""#), ("0", "0"), ("0o17", "15"), ("0x1F", "31"), ("0xffffffffffffffffffff", "1208925819614629174706175"),
    ("0b101", #""0b101""#), ("1_000", #""1_000""#), ("12:30:45", #""12:30:45""#), ("2024-01-31", #""2024-01-31""#), ("2024-01-31T10:00:00Z", #""2024-01-31T10:00:00Z""#),
    (".5", "0.5"), ("-.5", "-0.5"), ("+1.5", "1.5"), ("1.", "1.0"), ("1.2.3", #""1.2.3""#), (".inf", #"".inf""#), (".nan", #"".nan""#), ("1e", #""1e""#), ("-", "[null]"), ("--", #""--""#), ("0x", #""0x""#),
    ("'yes'", #""yes""#), ("!!str 12", #""12""#), ("!!int '12'", "12"), ("!!bool yes", "true"), ("!!float 1", "1"), (".", #"".""#), ("1e5", "1e5"), ("<<", #""<<""#),
])
func readsPlainValuesDeliberately(_ yaml: String, _ json: String) throws {
    let text = try convert("a: \(yaml == "-" ? "\n- " : yaml)")
    #expect(text == #"{"a":\#(json)}"#)
    _ = try JSONValue(parsing: text)
}

@Test func saysWhatStayedText() throws {
    #expect(try YAMLToJSON.convert("a: no\nb: 0123\nc: 2024-01-01").note == "Valid YAML. Kept as text: no, 0123")
    #expect(try YAMLToJSON.convert("a: !Ref x").note == "Valid YAML. Left out tags such as !Ref")
    #expect(try YAMLToJSON.convert("a: 1").note == "Valid YAML")
}

@Test func followsAnchorsAndMerges() throws {
    #expect(try convert("a: &x {k: 1, j: 2}\nb: *x") == #"{"a":{"k":1,"j":2},"b":{"k":1,"j":2}}"#)
    // The keys in the object have priority for all positions of <<. Earlier sources have priority over later
    // sources.
    #expect(try convert("a: &a {k: 1, j: 2}\nb: &b {j: 3, l: 4}\nc:\n  <<: [*a, *b]\n  k: 9") == #"{"a":{"k":1,"j":2},"b":{"j":3,"l":4},"c":{"j":2,"l":4,"k":9}}"#)
    #expect(try convert("'<<': 1") == #"{"<<":1}"#)
}

@Test func readsSeveralDocuments() throws {
    #expect(try convert("a: 1\n---\nb: 2\n") == #"[{"a":1},{"b":2}]"#)
    #expect(try YAMLToJSON.convert("a: 1\n---\nb: 2\n---\n").note == "2 documents, put in one list. Left out 1 empty document")
    #expect(try convert("---\na: 1\n---\n") == #"{"a":1}"#)
    #expect(try convert("---\n") == "null")
}

@Test func keepsBlocksAndText() throws {
    #expect(try convert("a: |\n  x\n   y\nb: >-\n  p\n  q\nc: \"\\u00e9\\n\"\n? k\n: v\n1: n\n") == #"{"a":"x\n y\n","b":"p q","c":"é\n","k":"v","1":"n"}"#)
}

@Test(arguments: [
    ("a: 1\na: 2", #"the key "a" is used twice"#), ("1: a\n'1': b", #"the key "1" is used twice"#), ("a: [1, 2", "1|Line 1: this [ is missing its ]"), ("a: \"x", "1|Line 1, column 6: this quote is never closed"),
    ("a: b: c", "1|Line 1, column 5: check the indentation here"), ("a:\n\tb: 1", "2|Line 2, column 1: use spaces instead of tabs"), ("a: *x", "1|Line 1, column 4: this alias has no matching"),
    ("[a]: 1", "this key is a list or an object"), ("a: 1\n b: 2", "2|Line 2"), ("a:\n  - 1\n  b: 2", "3|Line 3"), ("", "0|There is nothing here yet"), ("# only", "0|There are only comments"), ("a: @x", "put the text in quotes"),
    ("<<: 5", "<< needs an object"), ("a: !!int x", "is tagged as a number"), ("a: \u{1}", "invisible control character"), ("a: 1\n{", "2|Line 2"),
])
func explainsYAMLErrors(_ yaml: String, _ expected: String) async {
    let message = await failure(yaml)
    #expect(message.contains(expected), "\(message)")
}

@Test(.timeLimit(.minutes(1))) func stopsAliasBombs() async {
    func bomb(_ separator: String) -> String {
        "a0: &a0 [x, x, x, x, x, x, x, x, x]\n" + (1...30).map { level in
            "a\(level): &a\(level) [" + Array(repeating: "*a\(level - 1)", count: 9).joined(separator: ",") + "]\n"
        }.joined() + separator
    }
    #expect(await failure(bomb("")).contains("expand to more than 10 MB"))
    // As keys, these would take Yams an almost infinite time to compare.
    for key in ["? *a30\n: 1\n", "*a30 : 1\n", "{ *a30 : 1 }\n", "[*a30]: 1\n", "b: {? *a30 : 1}\n"] {
        #expect(await failure("x: 1\n" + bomb(key)).contains("JSON keys must be text"), "\(key)")
    }
    let long = "a: &a " + String(repeating: "x", count: 100_000) + "\nb: [" + Array(repeating: "*a", count: 10_000).joined(separator: ",") + "]"
    #expect(await failure(long).contains("expand to more than 10 MB"))
    let merges = "m0: &m0 {k: 1}\n" + (1...40).map { "m\($0): &m\($0)\n  <<: [*m\($0 - 1), *m\($0 - 1), *m\($0 - 1)]\n" }.joined()
    #expect(await failure(merges).contains("expand to more than 10 MB"))
}

@Test func survivesDeepNesting() async {
    for text in [String(repeating: "[", count: 100_000), String(repeating: "- ", count: 100_000), String(repeating: "? ", count: 100_000), String(repeating: "{a: ", count: 100_000),
                 String(repeating: "[", count: 900) + String(repeating: "]", count: 900)] {
        #expect(await failure(text).contains("nested too deeply"), "\(text.prefix(4))")
    }
}

@Test func ordinaryAliasesAreNotRefused() async {
    let text = "d: &d {x: 1}\nq: \"really? yes\"\n" + (0..<200).map { "s\($0):\n  <<: *d\n  y: 2\n" }.joined()
    #expect(await failure(text) == "valid")
}
