import Foundation
import Testing
@testable import DevText

private func show(_ rows: [Diff.InlineRow]) -> [String] {
    rows.map { row in
        let text = row.line.pieces.map { $0.isChanged ? "[\($0.text)]" : $0.text }.joined()
        return switch row.kind {
        case .same: " " + text
        case .removed: "-" + text
        case .added: "+" + text
        case .skipped: "…\(row.line.number)"
        }
    }
}
private func inline(_ a: String, _ b: String) -> [String] { show(Diff.inline(Diff.compare(a, b).rows)) }

@Test func marksChangesWithinALine() {
    #expect(inline("a\nlet x = 1\nb", "a\nlet x = 25\nb\nc") == [" a", "-let x = [1]", "+let x = [25]", " b", "+c"])
    #expect(Diff.compare("a\nlet x = 1\nb", "a\nlet x = 25\nb\nc").note == "2 lines added, 1 removed")
    // There are no equal words. Thus the color of the line marks the full line.
    #expect(inline("foo", "bar") == ["-foo", "+bar"])
}

@Test func pairsLinesThatResembleEachOther() {
    #expect(inline("the cat sat down", "brand new line\nthe dog sat down") == ["-the [cat] sat down", "+brand new line", "+the [dog] sat down"])
    let rows = Diff.compare("the cat sat down", "brand new line\nthe dog sat down").rows
    #expect(rows.count == 2)
    guard case .changed(let old, let new) = rows[1] else { Issue.record("no pair"); return }
    #expect(old?.number == 1 && new?.number == 2)
}

@Test func hidesUnchangedLines() {
    let lines = (1...20).map(String.init)
    var changed = lines
    changed[9] = "ten"
    #expect(inline(lines.joined(separator: "\n"), changed.joined(separator: "\n")) == ["…6", " 7", " 8", " 9", "-10", "+ten", " 11", " 12", " 13", "…7"])
}

@Test func explainsInvisibleDifferences() {
    #expect(Diff.compare("a\nb", "a\nb").note == "The texts are the same")
    #expect(Diff.compare("a\nb", "a\nb\n").note == "Only line breaks differ, such as one at the end")
    #expect(Diff.compare("a\r\nb", "a\nb").note.hasPrefix("Only the line endings differ"))
    #expect(Diff.compare("", "").rows.isEmpty)
    #expect(Diff.compare("", "a").added == 1)
    // The two forms of é look the same, and Swift says that they are equal. But the bytes are different.
    #expect(Diff.compare("caf\u{E9} x", "cafe\u{301} x").removed == 1)
}

@Test func findsTheShortestDifference() {
    var generator = SeededGenerator(seed: 7)
    for _ in 0..<3_000 {
        let a = (0..<Int.random(in: 0...12, using: &generator)).map { _ in Int32.random(in: 0...4, using: &generator) }
        let b = (0..<Int.random(in: 0...12, using: &generator)).map { _ in Int32.random(in: 0...4, using: &generator) }
        let pairs = Matcher(a, b).run()
        #expect(pairs.allSatisfy { a[$0.0] == b[$0.1] })
        #expect(zip(pairs, pairs.dropFirst()).allSatisfy { $0.0 < $1.0 && $0.1 < $1.1 })
        var longest = [[Int]](repeating: [Int](repeating: 0, count: b.count + 1), count: a.count + 1)
        for i in a.indices { for j in b.indices { longest[i + 1][j + 1] = a[i] == b[j] ? longest[i][j] + 1 : max(longest[i][j + 1], longest[i + 1][j]) } }
        #expect(pairs.count == longest[a.count][b.count], "\(a) \(b)")
    }
}

@Test(.timeLimit(.minutes(1))) func copesWithLargeTexts() {
    let base = (0..<100_000).map { "line \($0) of the file" }
    var edited = base
    for index in stride(from: 50, to: 100_000, by: 100) { edited[index] = "edited \(index)" }
    let few = Diff.compare(base.joined(separator: "\n"), edited.joined(separator: "\n"))
    #expect(few.added == 1_000 && few.removed == 1_000)

    // First no equal lines, then the same small group of lines many times.
    let other = Diff.compare(base.joined(separator: "\n"), base.map { $0 + "!" }.joined(separator: "\n"))
    #expect(other.added == 100_000 && other.isCut && other.rows.count == Diff.maximumRows)
    var generator = SeededGenerator(seed: 3)
    func noise() -> String { (0..<60_000).map { _ in "\(Int.random(in: 0...5, using: &generator))" }.joined(separator: "\n") }
    let noisy = Diff.compare(noise(), noise())
    #expect(noisy.added > 0)
    _ = Diff.compare(String(repeating: "x y ", count: 500_000), String(repeating: "x z ", count: 500_000))
}

/// A minified file has one very long line.
@Test func aChangeAtTheEndOfAVeryLongLineShows() {
    let start = String(repeating: "x", count: 4_990) + "é"
    guard case .changed(let old?, let new?)? = Diff.compare(start + "a", start + "b").rows.first else { Issue.record("no row"); return }
    #expect(old.pieces != new.pieces)
    #expect(old.pieces.map(\.text).joined().hasSuffix("a") && new.pieces.map(\.text).joined().hasSuffix("b"))
}
