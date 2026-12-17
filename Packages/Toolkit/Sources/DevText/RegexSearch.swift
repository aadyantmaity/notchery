import Foundation
import Synchronization

/// Searches text with a Swift regex, and stops the search when it takes too long.
///
/// The regex engine of Swift has no cancel function, and some patterns take almost infinite time. An example is
/// `(a+)+$` on 25 letters. Thus the search runs on its own thread, and the engine reads the text through
/// `GuardedText`. After the time limit, the next character that the engine reads ends that thread. The memory of
/// that search stays in use until the app quits.
enum RegexSearch {
    struct Flags: OptionSet, Hashable, Sendable {
        let rawValue: Int
        static let ignoreCase = Flags(rawValue: 1)
        static let lineAnchors = Flags(rawValue: 2)
        static let dotMatchesLineBreaks = Flags(rawValue: 4)
    }

    struct Request: Hashable, Sendable {
        var pattern: String
        var flags: Flags
        var text: String
    }

    struct Group: Sendable, Equatable { let name: String; let text: String? }
    /// The offsets are UTF-16 units of the searched text.
    struct Match: Sendable, Equatable { let range: Range<Int>; let text: String; let groups: [Group] }

    struct Found: Sendable, Equatable {
        /// The first `maximumMatches` matches.
        var matches: [Match]
        var count: Int
        /// The text of the search. It can be shorter than the input.
        var text: String
        var isCut: Bool
    }

    enum Outcome: Sendable, Equatable {
        case found(Found)
        case invalid(String)
        case tooSlow
        case replaced
        /// Earlier searches did not stop, thus no new search started.
        case busy
    }

    static let maximumText = 50_000
    static let maximumPattern = 2_000
    static let maximumMatches = 500

    static func searchedText(_ text: String) -> (String, isCut: Bool) {
        guard text.utf8.count > maximumText else { return (text, false) }
        var start = String(decoding: text.utf8.prefix(maximumText), as: UTF8.self)
        // The cut can be in the middle of a character.
        while start.unicodeScalars.last == "\u{FFFD}" { start.unicodeScalars.removeLast() }
        return (start, true)
    }

    /// Compiles the pattern and searches on the current thread. `guarded` has the same text as `text`.
    static func search(_ request: Request, in text: String, guarded: String, isCut: Bool) -> Outcome {
        let regex: Regex<AnyRegexOutput>
        do {
            regex = try Regex(request.pattern)
                .ignoresCase(request.flags.contains(.ignoreCase))
                .anchorsMatchLineEndings(request.flags.contains(.lineAnchors))
                .dotMatchesNewlines(request.flags.contains(.dotMatchesLineBreaks))
        } catch {
            return .invalid(explain(error))
        }
        let found = guarded.matches(of: regex)
        func offsets(_ range: Range<String.Index>) -> Range<Int> {
            range.lowerBound.utf16Offset(in: guarded)..<range.upperBound.utf16Offset(in: guarded)
        }
        func slice(_ range: Range<Int>) -> String {
            String(text[String.Index(utf16Offset: range.lowerBound, in: text)..<String.Index(utf16Offset: range.upperBound, in: text)])
        }
        let matches = found.prefix(maximumMatches).map { match in
            let range = offsets(match.range)
            let groups = match.output.enumerated().dropFirst().map { number, element in
                Group(name: element.name ?? "Group \(number)", text: element.range.map { slice(offsets($0)) })
            }
            return Match(range: range, text: slice(range), groups: groups)
        }
        return .found(Found(matches: matches, count: found.count, text: text, isCut: isCut))
    }

    static func explain(_ error: any Error) -> String {
        let text = "\(error)".split(separator: "\n").first.map(String.init) ?? ""
        guard !text.isEmpty, text.count < 160 else { return "This pattern is not valid." }
        if text == "expected ')'" { return "A ( is never closed. Add the missing ), or write \\( for a plain bracket." }
        if text == "expected ']'" || text == "expected custom character class members" {
            return "A [ is never closed. Add the missing ], or write \\[ for a plain bracket."
        }
        if text.hasPrefix("quantifier"), text.hasSuffix("must appear after expression") {
            return "There is nothing to repeat here: \(text). Write \\ before it to match it as it is."
        }
        return "This pattern is not valid: \(text)."
    }
}

/// Finds patterns such as `(?:(?:^){60000}){60000}`. They read almost no text, thus the time limit cannot stop them.
enum RegexRepeats {
    static let maximum = 10_000_000.0

    static func areTooMany(_ pattern: String) -> Bool {
        let characters = Array(pattern.unicodeScalars)
        /// The number of steps in each open group, with its repeats.
        var groups = [0.0]
        /// The steps of the last part, which a repeat count multiplies.
        var last = 0.0
        var index = 0
        while index < characters.count {
            switch characters[index] {
            case "\\":
                index += 1
                last = 1
                // The braces in \\u{1F600} and \\p{Lu} are not a repeat count.
                if index + 1 < characters.count, "uxpPNk".unicodeScalars.contains(characters[index]), characters[index + 1] == "{" {
                    while index < characters.count, characters[index] != "}" { index += 1 }
                }
            case "[":
                var depth = 1
                while depth > 0, index + 1 < characters.count {
                    index += 1
                    if characters[index] == "\\" { index += 1 } else if characters[index] == "[" { depth += 1 } else if characters[index] == "]" { depth -= 1 }
                }
                last = 1
            case "(":
                groups.append(0)
                last = 0
            case ")":
                last = groups.count > 1 ? max(1, groups.removeLast()) : 1
            case "{":
                var digits = [""]
                var end = index + 1
                // Swift permits spaces in a count.
                while end < characters.count, characters[end] == "," || characters[end] == " " || ("0"..."9").contains(characters[end]) {
                    if characters[end] == " " {} else if characters[end] == "," { digits.append("") } else { digits[digits.count - 1].unicodeScalars.append(characters[end]) }
                    end += 1
                }
                if end < characters.count, characters[end] == "}", end > index + 1 {
                    let repeated = last * max(1, digits.compactMap(Double.init).max() ?? 1)
                    // The group already contains the steps of one pass.
                    groups[groups.count - 1] += repeated - last
                    if groups[groups.count - 1] > maximum { return true }
                    last = repeated
                    index = end + 1
                    continue
                }
            case " ", "\t", "\n":
                // With the x flag, a count can follow after a space.
                index += 1
                continue
            default: last = 1
            }
            groups[groups.count - 1] += last
            if groups[groups.count - 1] > maximum { return true }
            index += 1
        }
        return false
    }
}

/// Runs one search at a time. A new search stops the previous search.
final class RegexRunner: Sendable {
    /// Threads that did not end after their time limit. This stays at 0 while `GuardedText` works.
    static let maximumStuck = 2

    private final class Job: Sendable {
        private let state: Mutex<CheckedContinuation<RegexSearch.Outcome, Never>?>
        let isStopped = Atomic(false)

        init(_ continuation: CheckedContinuation<RegexSearch.Outcome, Never>) { state = Mutex(continuation) }

        /// Only the first result is valid.
        func finish(_ outcome: RegexSearch.Outcome) {
            let continuation = state.withLock { state in
                defer { state = nil }
                return state
            }
            continuation?.resume(returning: outcome)
        }
    }

    private struct State {
        var current: Job?
        /// Threads that did not end yet, with the current thread included.
        var running = 0
        /// This increases with each new search and each stop. Only the search with the latest number can start.
        var ticket = 0
    }

    private let state = Mutex(State())
    private let limit: Duration
    private let isGuarded: Bool

    /// If `isGuarded` is false, slow searches continue, as if `GuardedText` did not work. Only tests use this.
    init(limit: Duration = .seconds(2), isGuarded: Bool = true) {
        self.limit = limit
        self.isGuarded = isGuarded
    }

    var runningThreads: Int { state.withLock { $0.running } }

    /// Also cancels a search that waits for its turn. Returns the number for the next search.
    @discardableResult
    func stop() -> Int {
        let (job, ticket) = state.withLock { state in
            defer { state.current = nil }
            state.ticket += 1
            return (state.current, state.ticket)
        }
        job?.isStopped.store(true, ordering: .relaxed)
        job?.finish(.replaced)
        return ticket
    }

    func run(_ request: RegexSearch.Request) async -> RegexSearch.Outcome {
        let ticket = stop()
        if request.pattern.utf8.count > RegexSearch.maximumPattern {
            return .invalid("This pattern is too long. The limit is \(RegexSearch.maximumPattern.formatted()) characters.")
        }
        if RegexRepeats.areTooMany(request.pattern) {
            return .invalid("The repeat counts in { } are too large together. Use smaller numbers.")
        }
        // A stopped search needs a short time to end.
        for _ in 0..<10 where runningThreads > Self.maximumStuck { try? await Task.sleep(for: .milliseconds(30)) }
        return await withCheckedContinuation { continuation in
            let job = Job(continuation)
            let refusal: RegexSearch.Outcome? = state.withLock { state in
                // A newer search can arrive during the wait.
                guard state.ticket == ticket else { return .replaced }
                guard state.running <= Self.maximumStuck else { return .busy }
                state.current = job
                state.running += 1
                return nil
            }
            if let refusal { job.finish(refusal); return }
            start(request, job)
            // Gives a result also if the thread does not end.
            Task.detached { [limit] in
                try? await Task.sleep(for: limit + .milliseconds(250))
                job.isStopped.store(true, ordering: .relaxed)
                job.finish(.tooSlow)
            }
        }
    }

    private func start(_ request: RegexSearch.Request, _ job: Job) {
        let deadline = ContinuousClock.now + limit
        let thread = Thread { [self] in
            let (text, isCut) = RegexSearch.searchedText(request.text)
            let guarded = isGuarded ? GuardedText.make(text) {
                guard job.isStopped.load(ordering: .relaxed) || ContinuousClock.now > deadline else { return }
                job.finish(.tooSlow)
                self.ended()
                Thread.exit()
            } : text
            let outcome = RegexSearch.search(request, in: text, guarded: guarded, isCut: isCut)
            job.finish(outcome)
            ended()
        }
        // The stack is sufficient for nested patterns. The priority is low, thus a search that does not stop does
        // not make the app slow.
        thread.stackSize = 16 << 20
        thread.qualityOfService = .utility
        thread.start()
    }

    private func ended() { state.withLock { $0.running -= 1 } }
}

/// Text that calls a function during a read.
///
/// Swift reads an `NSString` from other code one character at a time, through `characterAtIndex:`. The code makes
/// the class at run time, because Swift cannot make a subclass of `NSString`. A future macOS could copy the text
/// first. Then the search does not call `check`, and `RegexRunner` uses its limit on blocked threads.
enum GuardedText {
    private final class Storage {
        let units: [UInt16]
        let check: () -> Void
        var reads = 0
        init(_ units: [UInt16], check: @escaping () -> Void) {
            self.units = units
            self.check = check
        }
    }

    private nonisolated(unsafe) static var key: UInt8 = 0

    private static func storage(_ object: AnyObject) -> Storage {
        // The code sets this immediately after it makes the object, and never changes it.
        let pointer = Unmanaged.passUnretained(object).toOpaque().load(fromByteOffset: offset, as: UnsafeRawPointer.self)
        return Unmanaged<Storage>.fromOpaque(pointer).takeUnretainedValue()
    }

    private static let offset: Int = type.flatMap { class_getInstanceVariable($0, "storage") }.map(ivar_getOffset) ?? 0

    private static let type: NSObject.Type? = {
        guard let new = objc_allocateClassPair(NSString.self, "NotcheryGuardedText", 0),
              class_addIvar(new, "storage", MemoryLayout<UnsafeRawPointer>.size, 3, "^v") else { return nil }
        let length: @convention(block) (AnyObject) -> Int = { storage($0).units.count }
        let character: @convention(block) (AnyObject, Int) -> UInt16 = { object, index in
            let storage = storage(object)
            storage.reads &+= 1
            if storage.reads & 0xFFF == 0 { storage.check() }
            return storage.units[index]
        }
        let copy: @convention(block) (AnyObject, UnsafeRawPointer?) -> Unmanaged<AnyObject> = { object, _ in .passRetained(object) }
        guard class_addMethod(new, #selector(getter: NSString.length), imp_implementationWithBlock(length), "Q@:"),
              class_addMethod(new, #selector(NSString.character(at:)), imp_implementationWithBlock(character), "S@:Q"),
              class_addMethod(new, NSSelectorFromString("copyWithZone:"), imp_implementationWithBlock(copy), "@@:^v")
        else { return nil }
        objc_registerClassPair(new)
        return new as? NSObject.Type
    }()

    /// A string that is equal to `text`. During a read, this calls `check` at intervals on the thread that reads.
    static func make(_ text: String, check: @escaping () -> Void) -> String {
        guard !text.isEmpty, let type, offset > 0, let object = type.init() as? NSString else { return text }
        let storage = Storage(Array(text.utf16), check: check)
        Unmanaged.passUnretained(object).toOpaque().storeBytes(of: UnsafeRawPointer(Unmanaged.passUnretained(storage).toOpaque()), toByteOffset: offset, as: UnsafeRawPointer.self)
        // The object keeps its storage in memory.
        objc_setAssociatedObject(object, &key, storage, .OBJC_ASSOCIATION_RETAIN)
        return object as String
    }
}

extension RegexSearch {
    /// A part of a line. Adjacent matches use two different shades.
    struct Piece: Sendable, Equatable { var text: String; var shade: Int? }

    /// The start of the searched text, divided into lines with marks on the matches.
    static func highlighted(_ found: Found, limit: Int = 10_000) -> [[Piece]] {
        let units = Array(found.text.utf16.prefix(limit))
        var lines: [[Piece]] = [[]]
        func add(_ range: Range<Int>, shade: Int?) {
            let range = range.clamped(to: 0..<units.count)
            guard !range.isEmpty else { return }
            let parts = String(decoding: units[range], as: UTF16.self).split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
            for (index, part) in parts.enumerated() {
                if index > 0 { lines.append([]) }
                if !part.isEmpty { lines[lines.count - 1].append(Piece(text: String(part), shade: shade)) }
            }
        }
        var position = 0
        for (index, match) in found.matches.enumerated() {
            add(position..<max(position, match.range.lowerBound), shade: nil)
            add(match.range, shade: index % 2)
            position = match.range.upperBound
        }
        add(position..<max(position, units.count), shade: nil)
        return lines
    }
}
