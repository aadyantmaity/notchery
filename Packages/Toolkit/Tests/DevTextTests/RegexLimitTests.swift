import Foundation
import Testing
@testable import DevText

private let nasty: [(String, String)] = [
    ("(?:){1000000000}", "a"), ("(?:(?:){100000}){100000}", "a"), ("(?:(?:(?:a?){1000}){1000}){1000}", "a"), ("(((a{100}){100}){100}){100}", "a"), ("(a{1,1000}){1,1000}b", String(repeating: "a", count: 2000)),
    ("(?:a?){50000}", ""), ("(?:a*)*", "b"), ("(?=(?:){1000000000})", "a"), ("(?:(?=a)){2000000000}", "a"), ("(?:\\b){2000000000}", "a b"), ("(?:^){2000000000}", "a"), ("(?:(?:(?:^){60000}){60000}){60000}", "a"),
    ("(.*)(.*)(.*)(.*)(.*)(.*)x", String(repeating: "a", count: 300)), ("^(\\w+\\s?)*$", String(repeating: "word ", count: 10) + "!"), ("(x+x+)+y", String(repeating: "x", count: 45)), ("(?<=.*)a", String(repeating: "ab", count: 400)), ("(a|aa)+$", String(repeating: "a", count: 60) + "b"),
    ("\\b", String(repeating: "a", count: 50_000)), ("\\b", String(repeating: "\u{301}", count: 20_000)), ("\\X+x", String(repeating: "👩\u{200D}", count: 9_000)), (".", String(repeating: "\u{301}", count: 24_000)), ("a", String(repeating: "\u{301}", count: 24_000)), ("\\w+\\b\\d", String(repeating: "é", count: 20_000)),
    ("(a*)*\\1b", String(repeating: "a", count: 40)), ("[a-z&&[^b]]*c", String(repeating: "a", count: 50_000)), ("(?i)straße", "STRASSE straße"), (String(repeating: "(", count: 200) + "a*" + String(repeating: ")*", count: 200), String(repeating: "a", count: 30) + "b"),
    (String(repeating: "(?:a|", count: 400) + "b" + String(repeating: ")", count: 400), String(repeating: "a", count: 30)), (String(repeating: "a?", count: 60) + String(repeating: "a", count: 60), String(repeating: "a", count: 59)), ("(?:a{0,30000}){0,30000}b", "aaaa"),
]

@Test(.timeLimit(.minutes(3))) func nastyPatternsEnd() async throws {
    var stuck: [String] = []
    let clock = ContinuousClock()
    for (pattern, text) in nasty {
        let runner = RegexRunner(limit: .milliseconds(500))
        let start = clock.now
        let outcome = await runner.run(.init(pattern: pattern, flags: [], text: text))
        let time = clock.now - start
        let name: String = switch outcome { case .found(let f): "found \(f.count)"; case .invalid(let m): m; default: "\(outcome)" }
        for _ in 0..<60 where runner.runningThreads > 0 { try await Task.sleep(for: .milliseconds(50)) }
        print("NASTY", pattern.prefix(40), "|", time, "|", name.prefix(100), "|", runner.runningThreads)
        if runner.runningThreads > 0 { stuck.append(String(pattern.prefix(60))) }
    }
    #expect(stuck == [], "These searches never stop, also after the time limit")
}

/// Set REGEX_LOCK to a pattern. The tool must operate after three searches with it.
@Test(.enabled(if: ProcessInfo.processInfo.environment["REGEX_LOCK"] != nil)) func toolStillWorksAfterNastyPatterns() async throws {
    let runner = RegexRunner(limit: .milliseconds(300))
    let pattern = ProcessInfo.processInfo.environment["REGEX_LOCK"]!
    for i in 0..<3 { _ = await runner.run(.init(pattern: pattern, flags: [], text: "a\(i)")) }
    try await Task.sleep(for: .seconds(3))
    let outcome = await runner.run(.init(pattern: "a", flags: [], text: "a"))
    print("LOCK", outcome, runner.runningThreads)
    if case .found = outcome {} else { Issue.record("\(outcome)") }
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["REGEX_FUZZ"] != nil), .timeLimit(.minutes(9))) func randomPatternsNeverCrash() async throws {
    let env = ProcessInfo.processInfo.environment
    var g = SeededGenerator(seed: UInt64(env["SEED"] ?? "1")!)
    let parts = ["a", "b", "é", "\\w", "\\W", "\\d", "\\s", "\\b", "\\B", "^", "$", ".", "\\X", "\\R", "\\h", "\\N", "\\K", "\\A", "\\z", "\\Z", "\\G", "\\y", "\\1", "\\2", "\\g{-1}", "\\k<n>", "(", "(?:", "(?=", "(?!", "(?<=", "(?<!", "(?>", "(?<n>", "(?i)", "(?i:", "(?-i)", "(?x)", "(?s)", "(?m)", "(?U)", "(?J)", "(?|", ")", ")", ")", ")", "|", "*", "+", "?", "??", "*+", "*?", "{2}", "{0,3}", "{2,}", "{0}", "{,2}", "{3,1}", "[", "[^", "]", "]", "[a-z]", "[[:alpha:]]", "[^\\W_]", "&&", "--", "~~", "-", "\\p{L}", "\\p{Lu}", "\\P{Script=Greek}", "\\p{name=x}", "\\N{LATIN SMALL LETTER A}", "\\u{301}", "\\u{1F600}", "\\x41", "\\x{110000}", "\\Q", "\\E", "#", " ", "\n", "👩‍👩‍👧", "🇳🇴", "e\u{301}", "\u{301}", "\\", "(?#c)", "(?C1)", "(?P<m>", "(?P=m)", "(?(1)a|b)", "(*ACCEPT)", "\\0", "\\c[", "ß", "İ", "ﬁ"]
    let letters = ["a", "b", "A", " ", "\n", "\r\n", "1", "é", "e\u{301}", "\u{301}", "👩‍👩‍👧", "🇳🇴", "ß", "İ", "ﬁ", "_", "\u{200D}", "\0"]
    let runner = RegexRunner(limit: .milliseconds(400))
    let log = FileHandle(forWritingAtPath: env["REGEX_FUZZ"]!)!
    var counts: [String: Int] = [:]
    var guardDiffers: [String] = []
    for _ in 0..<Int(env["N"] ?? "20000")! {
        let pattern = (0...Int.random(in: 0...9, using: &g)).map { _ in parts.randomElement(using: &g)! }.joined()
        let text = (0..<Int.random(in: 0...12, using: &g)).map { _ in letters.randomElement(using: &g)! }.joined()
        let flags = RegexSearch.Flags(rawValue: Int.random(in: 0...7, using: &g))
        try log.truncate(atOffset: 0); try log.write(contentsOf: Data("\(pattern.debugDescription) \(text.debugDescription) \(flags)".utf8))
        let request = RegexSearch.Request(pattern: pattern, flags: flags, text: text)
        let outcome = await runner.run(request)
        switch outcome {
        case .found(let found):
            counts["found", default: 0] += 1
            _ = RegexSearch.highlighted(found)
            let joined = RegexSearch.highlighted(found).map { $0.map(\.text).joined() }.joined()
            if joined != text.filter({ !$0.isNewline }) { counts["highlight", default: 0] += 1; if counts["highlight"]! < 5 { print("HL", pattern.debugDescription, text.debugDescription, joined.debugDescription) } }
            let plain = RegexSearch.search(request, in: text, guarded: text, isCut: false)
            if plain != outcome { guardDiffers.append("\(pattern.debugDescription) \(text.debugDescription)") }
        case .invalid: counts["invalid", default: 0] += 1
        default: counts["\(outcome)", default: 0] += 1; print("ODD", outcome, pattern.debugDescription, text.debugDescription)
        }
    }
    print("REGEXFUZZ", counts, "guard differs", guardDiffers.count, guardDiffers.sorted { $0.count < $1.count }.prefix(5), "threads", runner.runningThreads)
}
