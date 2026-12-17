import Foundation
import Testing
@testable import Everyday

private func count(_ text: String) -> WordCount { WordCount(text)! }

@Test(arguments: [
    ("", 0, 0, 0), ("Hello, world!", 2, 13, 1), ("don't well-known 3.14 and/or", 4, 28, 1), ("one—two", 2, 7, 1), ("- a * b", 2, 7, 1), ("   ", 0, 3, 1),
    ("a\nb", 2, 3, 2), ("a\r\nb\r\n", 2, 4, 2), ("a\rb", 2, 3, 2), ("a\n\n", 1, 3, 2), ("\n", 0, 1, 1),
    ("café cafe\u{301}", 2, 9, 1), ("👨‍👩‍👧 🇫🇷 👍🏽 1️⃣", 0, 7, 1), ("hi 👋 there", 2, 10, 1), ("naïve Привет עברית العربية", 4, 26, 1), ("안녕하세요 세계", 2, 8, 1),
    ("東京は日本の首都です", 6, 10, 1), ("今天天气很好。我们去公园", 7, 12, 1), ("สวัสดีครับวันนี้อากาศดีมาก", 5, 19, 1), ("iPhoneを買う", 3, 9, 1),
])
func counts(text: String, words: Int, characters: Int, lines: Int) {
    let result = count(text)
    #expect(result.characters == text.count)
    #expect(result.words == words, "\(text)")
    #expect(result.characters == characters, "\(text)")
    #expect(result.lines == lines, "\(text)")
}

@Test func spacesAndReadingTime() {
    #expect(count("a b—c\r\n").charactersWithoutSpaces == 4)
    #expect(count("今天。").charactersWithoutSpaces == 3)
    #expect(count("").readingTime == "0 min")
    #expect(count("hello").readingTime == "Under 1 min")
    #expect(count(String(repeating: "word ", count: 238 * 5)).readingTime == "5 min")
    #expect(count(String(repeating: "word ", count: 238 * 90)).readingTime == "1 h 30 min")
    #expect(count(String(repeating: "字", count: 1500)).readingTime == "3 min")
}

@Test(arguments: ["The quick brown fox. ", "今天天气很好，我们去公园", "字", "a", "👨‍👩‍👧 ", "a\r\n"])
func tenMegabytesAreQuick(piece: String) async {
    let text = NSMutableString(string: String(repeating: piece, count: 10_000_000 / piece.utf8.count)) as String
    let clock = ContinuousClock(), start = clock.now
    let result = await WordCount.count(text)
    let time = clock.now - start
    print("WORDS", piece.debugDescription, time)
    #expect(result?.characters == 10_000_000 / piece.utf8.count * piece.count)
    #expect(time < .seconds(32), "\(time)")
}

/// The Thai dictionary of the system is slow. Thus the work must stop immediately when the text changes.
@Test(arguments: ["The quick brown fox. ", "ไทย"]) func countingCanBeCancelled(piece: String) async {
    let text = String(repeating: piece, count: 10_000_000 / piece.utf8.count)
    let task = Task { await WordCount.count(text) }
    task.cancel()
    #expect(await task.value == nil as WordCount?)
    var asked = 0
    #expect(WordCount(text) { asked += 1; return asked == 3 } == nil as WordCount?)
    #expect(asked == 3)
}
