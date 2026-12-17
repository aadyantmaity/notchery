import Foundation
import Testing
@testable import Core

@Test func jsonKeepsOrderAndNumbers() throws {
    let text = #"{"z":1.10,"a":12345678901234567890123,"m":[true,null,-0,1E+2],"e":{}}"#
    #expect(try JSONValue(parsing: text).serialized(indent: nil) == text)
}

@Test func jsonPrettyPrints() throws {
    #expect(try JSONValue(parsing: #"{"a":[1,{"b":"c"}],"d":[]}"#).serialized()
        == "{\n  \"a\": [\n    1,\n    {\n      \"b\": \"c\"\n    }\n  ],\n  \"d\": []\n}")
}

@Test func jsonDecodesEscapes() throws {
    #expect(try JSONValue(parsing: #""\u00e9\ud83d\ude00\n\"\\\/""#) == .string("é😀\n\"\\/"))
    #expect(JSONValue.string("\u{1}\t").serialized() == #""\u0001\t""#)
}

@Test func jsonReportsWhereItBroke() {
    #expect(throws: JSONParseError(message: "Expected a key in double quotes", line: 3, column: 1)) {
        try JSONValue(parsing: "{\n  \"é\": 1,\n}")
    }
}

@Test(arguments: ["", "{", "[1,]", "01", "1.", "nul", "\"a", "\"\\x\"", "\"\\ud800\"", "{} x", "'a'", "\"\n\"", "-"])
func jsonRejects(_ text: String) {
    #expect(throws: JSONParseError.self) { try JSONValue(parsing: text) }
}

@Test func jsonRejectsDeepNestingWithoutCrashing() {
    #expect(throws: JSONParseError.self) { try JSONValue(parsing: String(repeating: "[", count: 100_000)) }
}

@Test func jsonSubscript() {
    var value = JSONValue.object([.init("a", .int(1)), .init("b", .int(2))])
    value["a"] = .int(3)
    value["c"] = .null
    value["b"] = nil
    #expect(value == .object([.init("a", .int(3)), .init("c", .null)]))
}
