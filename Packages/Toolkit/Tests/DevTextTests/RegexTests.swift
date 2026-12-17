import Foundation
import Testing
@testable import DevText

private func find(_ pattern: String, _ text: String, _ flags: RegexSearch.Flags = []) async -> RegexSearch.Outcome {
    await RegexRunner(limit: .seconds(20)).run(.init(pattern: pattern, flags: flags, text: text))
}
private func texts(_ outcome: RegexSearch.Outcome) -> [String] {
    if case .found(let found) = outcome { found.matches.map(\.text) } else { ["\(outcome)"] }
}

@Test func findsMatchesAndGroups() async {
    guard case .found(let found) = await find(#"(?<user>\w+)@(\w+)(x)?"#, "é ann@home, bob@work") else { Issue.record("failed"); return }
    #expect(found.matches.map(\.range) == [2..<10, 12..<20])
    #expect(found.matches[0].groups == [.init(name: "user", text: "ann"), .init(name: "Group 2", text: "home"), .init(name: "Group 3", text: nil)])
}

@Test func appliesFlags() async {
    #expect(texts(await find("a", "aA")) == ["a"])
    #expect(texts(await find("a", "aA", .ignoreCase)) == ["a", "A"])
    #expect(texts(await find("^b", "a\nb")) == [])
    #expect(texts(await find("^b", "a\nb", .lineAnchors)) == ["b"])
    #expect(texts(await find("a.b", "a\nb")) == [])
    #expect(texts(await find("a.b", "a\nb", .dotMatchesLineBreaks)) == ["a\nb"])
}

/// Text that calls a function during a read must operate as all other text does.
@Test(arguments: ["\\w+", ".", "^.*$", "\\b", "(?<=a)b|é", "\\X", "[^a-z\\s]+", "(a|b)*?c", "\\d{2,}", "$", "x*"])
func guardedTextGivesTheSameMatches(_ pattern: String) async throws {
    for text in ["hello wörld 12 34\r\nab e\u{301}é 👩‍👩‍👧 🇳🇴🇸🇪 abc", "", "a", "\n\n", "ASCII only, 123 abc"] {
        for flags in [RegexSearch.Flags.ignoreCase, .lineAnchors, []] {
            let request = RegexSearch.Request(pattern: pattern, flags: flags, text: text)
            let plain = RegexSearch.search(request, in: text, guarded: text, isCut: false)
            #expect(await find(pattern, text, flags) == plain, "\(pattern) \(text)")
        }
    }
}

@Test func explainsMistakes() async {
    #expect(await find("(a", "a") == .invalid("A ( is never closed. Add the missing ), or write \\( for a plain bracket."))
    for pattern in ["[a", "a**", "[z-a]", "\\p{Foo}", "\\k<m>", "a{3,1}", "(?R)", "*", "\\"] {
        guard case .invalid(let message) = await find(pattern, "a") else { Issue.record("accepted \(pattern)"); continue }
        #expect(message.count > 20 && message.hasSuffix("."), "\(message)")
    }
    for pattern in [String(repeating: "(", count: 1_000) + String(repeating: ")", count: 1_000), String(repeating: "a", count: 5_000)] {
        guard case .invalid = await find(pattern, "a") else { Issue.record("accepted"); continue }
    }
}

private let slow = RegexSearch.Request(pattern: "(a+)+$", flags: [], text: String(repeating: "a", count: 40) + "b")

@Test(.timeLimit(.minutes(1))) func stopsSlowPatternsForReal() async throws {
    let runner = RegexRunner(limit: .milliseconds(300))
    for _ in 0..<4 { #expect(await runner.run(slow) == .tooSlow) }
    try await Task.sleep(for: .milliseconds(300))
    // The threads ended. The app did not only ignore them.
    #expect(runner.runningThreads == 0)
    #expect(texts(await runner.run(.init(pattern: "a", flags: [], text: "a"))) == ["a"])
}

@Test(.timeLimit(.minutes(1))) func newSearchReplacesTheOldOne() async throws {
    let runner = RegexRunner(limit: .seconds(30))
    var stopped: [Task<RegexSearch.Outcome, Never>] = []
    for _ in 0..<12 {
        // On a busy Mac, a task can start late. Then it would be the newest search.
        let (begins, began) = AsyncStream<Void>.makeStream()
        stopped.append(Task { began.finish(); return await runner.run(slow) })
        for await _ in begins {}
        try await Task.sleep(for: .milliseconds(40))
    }
    #expect(texts(await runner.run(.init(pattern: "b", flags: [], text: "abc"))) == ["b"])
    for task in stopped { #expect(await task.value == .replaced) }
    for _ in 0..<100 where runner.runningThreads > 0 { try await Task.sleep(for: .milliseconds(50)) }
    #expect(runner.runningThreads == 0)
}

/// A search that waits for blocked searches must stop when there is a newer search.
@Test(.timeLimit(.minutes(1))) func waitingSearchGivesWayToANewerOne() async throws {
    let runner = RegexRunner(limit: .seconds(20), isGuarded: false)
    let stuck = RegexSearch.Request(pattern: ".*x", flags: [], text: String(repeating: "a", count: 12_000))
    var tasks: [Task<RegexSearch.Outcome, Never>] = []
    for count in 1...3 {
        tasks.append(Task { await runner.run(stuck) })
        while runner.runningThreads < count { try await Task.sleep(for: .milliseconds(2)) }
    }
    let waiting = Task { await runner.run(.init(pattern: "old", flags: [], text: "old")) }
    try await Task.sleep(for: .milliseconds(100))
    runner.stop()
    #expect(await waiting.value == .replaced)
    for task in tasks { _ = await task.value }
}

/// If a future macOS does not read the text through `GuardedText`, blocked searches must not collect.
@Test(.timeLimit(.minutes(1))) func neverPilesUpWhatItCannotStop() async {
    let runner = RegexRunner(limit: .milliseconds(100), isGuarded: false)
    // This takes some seconds and then ends. Thus the test leaves no work.
    let request = RegexSearch.Request(pattern: ".*x", flags: [], text: String(repeating: "a", count: 12_000))
    var outcomes: [RegexSearch.Outcome] = []
    for _ in 0..<5 { outcomes.append(await runner.run(request)) }
    #expect(runner.runningThreads <= RegexRunner.maximumStuck + 1)
    #expect(outcomes.prefix(3).allSatisfy { $0 == .tooSlow } && outcomes.last == .busy, "\(outcomes)")
}

@Test func limitsTheText() async {
    let (text, isCut) = RegexSearch.searchedText(String(repeating: "é", count: 40_000))
    #expect(isCut && text.count == 25_000 && !text.contains("\u{FFFD}"))
    guard case .found(let found) = await find("a", String(repeating: "a ", count: 2_000)) else { Issue.record("failed"); return }
    #expect(found.count == 2_000 && found.matches.count == RegexSearch.maximumMatches)
}

@Test func splitsHighlightsIntoLines() async {
    guard case .found(let found) = await find("b\\nc|d", "ab\ncdd\n\ne") else { Issue.record("failed"); return }
    #expect(RegexSearch.highlighted(found) == [
        [.init(text: "a", shade: nil), .init(text: "b", shade: 0)],
        [.init(text: "c", shade: 0), .init(text: "d", shade: 1), .init(text: "d", shade: 0)], [], [.init(text: "e", shade: nil)],
    ])
}

@Test func repeatCountsAreAddedAndMultiplied() {
    #expect(RegexRepeats.areTooMany("(?:(?:^){60000}){60000}"))
    #expect(RegexRepeats.areTooMany(String(repeating: "(?:^){9999999}", count: 100)))
    for usual in [#"\u{20000}{600}"#, #"(\d{1,3}\.){3}\d{1,3}"#, #"\p{Lu}{2,10}"#, "[a-z]{1,1000}", "a{,5}", "{", "x{2"] {
        #expect(!RegexRepeats.areTooMany(usual), "\(usual)")
    }
}

@MainActor @Test func resetRemovesTheResult() async throws {
    let latest = LatestResult<Int>()
    latest.update(immediately: true) { 1 }
    #expect(latest.value == 1)
    latest.reset()
    #expect(latest.value == nil && !latest.isWorking)
    latest.update(immediately: false) { Thread.sleep(forTimeInterval: 0.1); return 2 }
    latest.reset()
    try await Task.sleep(for: .milliseconds(300))
    #expect(latest.value == nil && !latest.isWorking, "a job from before the reset gives no result")
}
