import Foundation
import NaturalLanguage

struct WordCount: Equatable, Sendable {
    /// Groups between spaces that contain a letter or a number. Thus "well-known" and "don't" are one word, and an
    /// emoji is not a word.
    /// Chinese, Japanese, Thai, Lao, Khmer and Burmese have no spaces. Thus the dictionary of the system finds their
    /// words.
    private(set) var words = 0
    /// A character as the reader sees it, for all storage formats. A Windows line ending is one character.
    private(set) var characters = 0
    private(set) var charactersWithoutSpaces = 0
    /// A line ending at the end of the text does not start a new line.
    private(set) var lines = 0
    /// People read Chinese and Japanese by character and not by word.
    private(set) var ideographs = 0
    private var ideographWords = 0

    static let wordsPerMinute = 238.0
    static let ideographsPerMinute = 500.0

    var readingSeconds: Int {
        let minutes = Double(words - ideographWords) / Self.wordsPerMinute + Double(ideographs) / Self.ideographsPerMinute
        return Int((minutes * 60).rounded(.up))
    }

    var readingTime: String {
        let seconds = readingSeconds
        if seconds == 0 { return "0 min" }
        if seconds < 60 { return "Under 1 min" }
        let minutes = Int((Double(seconds) / 60).rounded())
        return minutes < 60 ? "\(minutes) min" : "\(Number(minutes / 60).text()) h" + (minutes % 60 == 0 ? "" : " \(minutes % 60) min")
    }

    /// Nil if the app cancelled the task because the text changed.
    @concurrent static func count(_ text: String) async -> WordCount? { WordCount(text) { Task.isCancelled } }

    init?(_ text: String, isCancelled: () -> Bool = { false }) {
        var text = text
        text.makeContiguousUTF8()
        var isInWord = false, endsWithNewline = false
        // To make this object takes longer than to use it. Thus the code makes it one time.
        lazy var tokenizer = NLTokenizer(unit: .word)
        var run = "", runLength = 0, runIsIdeographic = false

        func dictionaryWords(_ text: String) -> Int {
            tokenizer.string = text
            var count = 0
            tokenizer.enumerateTokens(in: text.startIndex..<text.endIndex) { _, _ in
                count += 1
                return true
            }
            return count
        }
        func finishRun() {
            guard runLength > 0 else { return }
            let found = dictionaryWords(run)
            words += found
            if runIsIdeographic { ideographWords += found }
            run.removeAll(keepingCapacity: true)
            runLength = 0
        }

        for character in text {
            characters += 1
            if characters & 0x3FF == 0, isCancelled() { return nil }
            let kind = Self.kind(character)
            endsWithNewline = kind == .newline
            if kind != .newline && kind != .space { charactersWithoutSpaces += 1 }
            if kind != .ideograph && kind != .unspaced { finishRun() }
            switch kind {
            case .newline:
                lines += 1
                isInWord = false
            case .space, .divider: isInWord = false
            case .letter:
                if !isInWord { words += 1; isInWord = true }
            case .mark: break
            case .ideograph, .unspaced:
                isInWord = false
                let isIdeograph = kind == .ideograph
                // This cuts long groups. Thus the app can cancel a count quickly. Real text has punctuation much
                // earlier.
                if runLength >= 1000 || isIdeograph != runIsIdeographic { finishRun() }
                runIsIdeographic = isIdeograph
                if isIdeograph { ideographs += 1 }
                run.append(character)
                runLength += 1
            }
        }
        finishRun()
        if characters > 0, !endsWithNewline { lines += 1 }
    }

    private enum Kind { case newline, space, divider, letter, mark, ideograph, unspaced }

    private static func kind(_ character: Character) -> Kind {
        if let byte = character.asciiValue {
            // "\r\n" becomes "\n" here.
            switch byte {
            case 0x30...0x39, 0x41...0x5A, 0x61...0x7A: return .letter
            case 0x0A...0x0D: return .newline
            case 0x20, 0x09: return .space
            default: return .mark
            }
        }
        if character.isNewline { return .newline }
        if character.isWhitespace { return .space }
        // "1" with a key around it is an emoji.
        guard let scalar = character.unicodeScalars.first, !character.unicodeScalars.contains("\u{20E3}") else { return .mark }
        switch scalar.value {
        // A dash without spaces around it also divides two words.
        case 0x2013, 0x2014: return .divider
        case 0x200B: return .space
        case 0x0E00...0x0EFF, 0x1000...0x109F, 0x1780...0x17FF, 0xAA60...0xAA7F, 0xA9E0...0xA9FF:
            return isLetterLike(scalar) ? .unspaced : .divider
        case 0x3005...0x3007, 0x3041...0x309F, 0x30A1...0x30FA, 0x30FC...0x30FF, 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xF900...0xFAFF,
             0xFF66...0xFF9D, 0x20000...0x3FFFF:
            return .ideograph
        // Full-width punctuation divides words.
        case 0x3001...0x303F, 0xFF01...0xFF0F, 0xFF1A...0xFF20, 0xFF3B...0xFF40, 0xFF5B...0xFF65: return .divider
        default: return isLetterLike(scalar) ? .letter : .mark
        }
    }

    private static func isLetterLike(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.properties.generalCategory {
        case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter, .decimalNumber, .letterNumber, .otherNumber,
             .nonspacingMark, .spacingMark: true
        default: false
        }
    }
}
