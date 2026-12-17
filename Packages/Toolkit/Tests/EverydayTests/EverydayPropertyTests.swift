import Core
import Foundation
import Testing
@testable import Everyday

private func calc(_ text: String) -> String { do { return try Calculator.answer(text).text(grouped: false) } catch { return "error: \(error.message)" } }
private func unit(_ text: String) -> String {
    do { let (r, v) = try Conversion(text: text).result(); return "\(v.text(places: 10, grouped: false)) \(r.to.symbol)" } catch { return "error: \(error.message)" }
}

/// The case of "mW" and "MW" differs by a factor of one thousand million.
@Test func milliwattsAreNotMegawatts() {
    #expect(unit("5 MW in W") == "5000000 W")
    let answer = unit("5 mW in W")
    #expect(answer == "0.005 W" || answer.hasPrefix("error"), "\(answer)")
    #expect(unit("1 Kib in B") != "1024 B", "Kib is kibibits")
}

@Test(arguments: ["how much is 5 mi in km", "5 mi is how many km"]) func plainQuestionsWork(_ text: String) { #expect(unit(text) == "8.04672 km") }

/// 38 digits are kept and 15 are shown, so a zero must show as 0.
@Test(arguments: ["1/3*3 - 1", "1 - 1/3 - 1/3 - 1/3", "√2*√2 - 2", "4/3 - 1 - 1/3", "100/7*7 - 100"]) func zeroShowsAsZero(_ text: String) { #expect(calc(text) == "0") }

/// Counts against a second implementation for text with spaces.
@Test func wordCountsMatchASplit() {
    var g = Seeded(seed: 3)
    let parts = ["word", "don't", "x1", "é", "e\u{301}", "well-known", "42", "🙂", "—", " ", "  ", "\n", "\r\n", "\t", "a", "Ω", "שלום", "مرحبا", "...", "\u{A0}", "\u{2028}", "🇳🇴"]
    for _ in 0..<20_000 {
        let text = (0..<Int.random(in: 0...12, using: &g)).map { _ in parts.randomElement(using: &g)! }.joined()
        let count = WordCount(text)!
        let words = text.split { $0.isWhitespace || $0 == "—" }.filter { $0.contains { $0.isLetter || $0.isNumber } }.count
        var lines = 0, open = false
        for c in text { if c.isNewline { lines += 1; open = false } else { open = true } }
        if count.words != words || count.characters != text.count || count.charactersWithoutSpaces != text.filter({ !$0.isWhitespace }).count || count.lines != lines + (open ? 1 : 0) {
            Issue.record("\(text.debugDescription) \(count) words \(words) lines \(lines)"); return
        }
    }
}

@Test func longInputIsQuick() {
    let clock = ContinuousClock()
    for (name, text) in [("parens", String(repeating: "(", count: 10_000)), ("neg", String(repeating: "-", count: 9_999) + "1"), ("spaces", String(repeating: " ", count: 9_999) + "1"), ("x", String(repeating: "x ", count: 5_000)), ("words", String(repeating: "of what is ", count: 900)), ("pow", "1.0000000000000000000000000001^999999999999999999"), ("q", String(repeating: "%", count: 9_000)), ("roots", String(repeating: "√", count: 3_300) + "2"), ("marks", String(repeating: "? ", count: 4_000))] {
        let time = clock.measure { _ = calc(text) }
        print("TIME", name, time)
        #expect(time < .seconds(4), "\(name)")
    }
}

@Test func daysRoundTripThroughTheDatePicker() {
    for number in stride(from: Day(1, 1, 1)!.number, through: Day(9999, 12, 31)!.number, by: 1) {
        // Only the picker uses Date, and it starts at 1600.
        guard number >= Day(1600, 1, 1)!.number else { continue }
        let date = Date(timeIntervalSince1970: Double(number - Day(1970, 1, 1)!.number) * 86400 + 43200)
        if Day(date).number != number { Issue.record("\(Day(date))"); return }
    }
}

/// "1️⃣" is one Character. It is between "0" and "9", but it has no ASCII value.
@Test func keycapEmojiDoNotCrash() async {
    await #expect(processExitsWith: .success) { _ = Suggestion.calculator(.text("Step 1️⃣: open the app")) }
    await #expect(processExitsWith: .success) { _ = Suggestion.units(.text("1️⃣ Pick a size\n2️⃣ Pay")) }
    await #expect(processExitsWith: .success) { _ = try? Calculator.answer("1️⃣ + 2") }
    await #expect(processExitsWith: .success) { _ = try? UnitQuery("5\u{301} km") }
}

/// SplitMix64. Thus a failure occurs again in the next run.
private struct Seeded: RandomNumberGenerator {
    var seed: UInt64
    mutating func next() -> UInt64 {
        seed &+= 0x9E37_79B9_7F4A_7C15
        var z = seed
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
