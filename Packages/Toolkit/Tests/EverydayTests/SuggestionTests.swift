import AppKit
import Core
import Foundation
import Testing
@testable import Everyday

private let registry = ToolRegistry(tools: EverydayModule.tools)
private func suggested(_ text: String) -> [String] { registry.suggestions(for: .text(text)).map(\.id) }

@Test func thereAreFiveToolsWithRealSymbols() {
    #expect(EverydayModule.tools.count == 5 && registry.tools.count == 5)
    for tool in EverydayModule.tools {
        #expect(tool.category == .everyday)
        #expect(NSImage(systemSymbolName: tool.symbol, accessibilityDescription: nil) != nil, "\(tool.symbol)")
    }
}

@Test(arguments: [
    ("15% of 80", "calculator"), ("12 * (3 + 4)", "calculator"), ("80 + 15%", "calculator"), ("2+2", "calculator"), ("2^10", "calculator"), ("1,200.50 + 99", "calculator"), ("what percent of 80 is 12?", "calculator"), ("15% off $80", "calculator"),
    ("100 / 4", "calculator"), ("350 - 125", "calculator"), ("(100 - 20) / 4", "calculator"), ("10 / 0 + 1", "calculator"), ("3 * 4 =", "calculator"), ("\n 3 * 4 \n", "calculator"),
    ("5 mi in km", "unit-converter"), ("5'11\" in cm", "unit-converter"), ("72f to c", "unit-converter"), ("how many km in 5 mi?", "unit-converter"), ("1 GB in MB", "unit-converter"), ("5 in in cm", "unit-converter"),
    ("2024-01-15 to 2024-03-01", "days-between"), ("Jan 5, 2024 - Mar 1, 2024", "days-between"),
])
func theRightToolIsSuggested(text: String, id: String) { #expect(suggested(text) == [id]) }

/// The texts from RankingTests in the app, and more texts that only look like calculations.
@Test(arguments: [
    #"{"job": "sync", "status": "queued", "retries": 2}"#, "SGVsbG8sIHdvcmxkISBUaGlzIGlzIGEgdGVzdC4=", "https://example.com/search?q=hello%20world%26more", "1765843200", "#0A6FE8", "SELECT id, name FROM users WHERE active = 1 ORDER BY name", "name: notch\nversion: 2\nitems:\n  - one\n  - two",
    "Hey, are we still on for lunch tomorrow?", "Note: buy milk", "Please select a seat from the list.", "password", "Thanks! I'll update the doc and create a new one.", "The quick brown fox jumps over the lazy dog.", "Homework 3 is due Friday at 5.", "hello",
    "42", "0", "-5", "3.14159", "1,234,567", "$19.99", "15%", "1e5", "(42)", "pi", "+1 (202) 555-0143", "(202) 555-0143", "555-0143", "555 - 1234", "+44 20 7946 0958", "+1 202 555 1234", "1-800-555-1234", "202.555.0143", "+15551234567",
    "2024-01-15", "01/15/2024", "1/15/2024", "15 - 1 - 2024", "2024 / 1 / 15", "15.01.2024", "2024-01-15T10:30:00Z", "10:30", "10:30 - 11:30", "9-5", "24/7", "1/2", "10-15%", "50%", "100%50",
    "1.2.3", "v1.2.3", "1.2.3-4", "10.0.0.1", "10.0.0.1/24", "/usr/local/bin", "1/2/3", "~/a/b", "C:\\x", "a + b", "x = 3 * 4", "i++", "foo(1 + 2)", "f(2)", "2x + 3", "let y = 2 + 2;", "arr[1]", "*/5 * * * *", "0 5 * * *", "// 1 + 1", "0x1F + 1", "#123", "1 + 1 = 2",
    "page 3 of 5", "3 of 5", "1920x1080", "1920 × 1080", "3 x 4", "4x4", "16:9", "5 stars", "C++", "2+ years", "5* hotel", "**bold**", "* 5", "- 5", "+ 5", "978-0-306-40615-7", "4111 1111 1111 1111", "4111-1111-1111-1111", "A4", "1st", "Save 20% off $50", "50% off",
    "5 mi", "10 min", "5 km to go", "3 in 5", "2 to 3", "5 mi in mi", "5 mi in kg", "in", "to", "3 days in a week", "1 in 5", "90-60-90", "7 - 10 days", "5 m to the left", "2024", "1 2 3", "1\n2\n3", "3 + 4\n5 + 6", "😀", "12\" vinyl",
])
func otherTextSuggestsNothing(text: String) { #expect(suggested(text) == []) }

@Test func copiedValuesAreHandedOver() {
    let scores = { (text: String) in Dictionary(uniqueKeysWithValues: EverydayModule.tools.map { ($0.id, $0.match(.text(text))) }) }
    #expect(scores("42")["calculator"] == 0)
    #expect(scores("5 mi")["unit-converter"] == 0)
    #expect(scores("2024-01-15")["days-between"] == 0)
    #expect(scores("hello")["word-counter"] == 0)
    #expect(scores("hello")["calculator"] == 0)
    #expect(scores("42")["coin-dice"] == 0)
}

@Test func wordCounterWaitsForLongProse() {
    let sentence = "The committee met on Tuesday to talk about the new library, and most people agreed with the plan. "
    #expect(suggested(sentence) == [])
    #expect(suggested(String(repeating: sentence, count: 5)) == [])
    #expect(suggested(String(repeating: sentence, count: 8)) == ["word-counter"])
    #expect(suggested(String(repeating: "今天天气很好，我们去公园散步。", count: 60)) == ["word-counter"])
    for text in [String(repeating: sentence, count: 8), String(repeating: sentence, count: 5000)] {
        #expect((0.5...0.55).contains(Suggestion.words(.text(text))))
    }
    for piece in [#"{"id": 1, "name": "Ann Lee"}, "#, "SGVsbG8s", "for (int i = 0; i < n; i++) { sum += a[i]; }\n", "SELECT id, user_name FROM users WHERE active = 1;\n", "12.5, 13.5, 14.0, ", "name: notch\nversion: 2\nitems_list:\n  - one_a\n", "2024-01-15 10:30:00 INFO server started ok\n", "     "] {
        #expect(suggested(String(repeating: piece, count: 5000 / piece.utf8.count)) == [], "\(piece)")
    }
}

@Test func filesAndNothingAreIgnored() {
    for tool in EverydayModule.tools {
        for input in [ToolInput.none, .text(" \n "), .files([URL(filePath: "/tmp/a.txt")])] { #expect(tool.match(input) == 0, "\(tool.id)") }
    }
}

@Test(arguments: ["a", "The quick brown fox. ", "1", "1+", "(", "\n", " ", "字"])
func hugeClipboardsAreQuick(piece: String) {
    let native = String(repeating: piece, count: 10_000_000 / piece.utf8.count)
    let bridged = NSMutableString(string: native) as String
    for text in [native, bridged] {
        let time = ContinuousClock().measure { for tool in EverydayModule.tools { _ = tool.match(.text(text)) } }
        #expect(time < .milliseconds(400), "\(piece): \(time)")
    }
}

@Test func aCalculationWithGroupedDigitsIsNotARange() {
    for text in ["1,200 - 500", "1200 - 500"] { #expect(Suggestion.calculator(.text(text)) >= 0.5, "\(text)") }
    for text in ["1,200 - 1,500", "10 - 12"] { #expect(Suggestion.calculator(.text(text)) < 0.5, "\(text)") }
}
