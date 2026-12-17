import Core
import Foundation

/// Decides if text is JSON, SQL or YAML. It examines only the start of the text, thus it is fast for all clipboards.
enum Detect {
    static let prefixBytes = 16_384

    /// The start of the text, and a value that tells if there is more text.
    static func start(of input: ToolInput) -> (bytes: [UInt8], isCut: Bool)? {
        guard let text = input.text else { return nil }
        // Reads native text directly. For other text, it copies only the necessary part.
        let start = text.utf8.prefix(prefixBytes + 1)
        let bytes = Array(start)
        guard bytes.count > prefixBytes else { return (bytes, false) }
        return (Array(bytes.prefix(prefixBytes)), true)
    }

    static func json(_ input: ToolInput) -> Double {
        guard let (bytes, isCut) = start(of: input) else { return 0 }
        return JSONLook(bytes, isCut: isCut).score
    }

    static func jsonObjects(_ input: ToolInput) -> Double {
        guard let (bytes, isCut) = start(of: input) else { return 0 }
        let look = JSONLook(bytes, isCut: isCut)
        return look.score >= 0.9 && look.objects > 0 ? 0.8 : 0
    }

    static func sql(_ input: ToolInput) -> Double {
        guard let (bytes, isCut) = start(of: input) else { return 0 }
        return SQLLook.score(bytes, isCut: isCut)
    }

    static func yaml(_ input: ToolInput) -> Double {
        guard let (bytes, isCut) = start(of: input) else { return 0 }
        return YAMLLook.score(bytes, isCut: isCut)
    }
}

// MARK: JSON

/// Reads as much JSON as possible. It stops at the first error. It knows the difference between incomplete text and
/// incorrect text.
struct JSONLook {
    enum Outcome { case complete, cut, broken }
    private(set) var outcome = Outcome.broken
    /// Keys with a colon after them.
    private(set) var keys = 0
    /// Objects with a minimum of one key.
    private(set) var objects = 0
    private(set) var listItems = 0
    private(set) var isList = false
    private(set) var isContainer = false

    var score: Double {
        guard isContainer else { return 0 }
        switch outcome {
        case .complete, .cut:
            if keys > 0 { return 0.97 }
            // [1] is usually a footnote, and [ ] is usually an item in a list of tasks.
            return listItems > 1 ? 0.92 : 0.3
        case .broken:
            // If the text starts as JSON, the tool can help to find the error.
            return keys > 0 ? 0.9 : 0
        }
    }

    private enum Expect { case value, valueOrEnd, key, keyOrEnd, colon, commaOrEnd, end }

    init(_ bytes: [UInt8], isCut: Bool) {
        var index = bytes.starts(with: [0xEF, 0xBB, 0xBF]) ? 3 : 0
        var stack: [(isObject: Bool, hasKey: Bool)] = []
        var expect = Expect.value

        func skipText() -> Bool {
            index += 1
            while index < bytes.count {
                if bytes[index] == UInt8(ascii: "\\") { index += 2; continue }
                if bytes[index] == UInt8(ascii: "\"") { index += 1; return true }
                if bytes[index] < 0x20 { return false }
                index += 1
            }
            return false
        }
        func finishedValue() { expect = stack.isEmpty ? .end : .commaOrEnd }

        while index < bytes.count {
            let byte = bytes[index]
            if byte == 0x20 || byte == 0x0A || byte == 0x0D || byte == 0x09 { index += 1; continue }
            switch (expect, byte) {
            case (.value, UInt8(ascii: "{")), (.valueOrEnd, UInt8(ascii: "{")):
                isContainer = true
                if stack.last?.isObject == false { listItems += 1 }
                stack.append((true, false))
                expect = .keyOrEnd
                index += 1
            case (.value, UInt8(ascii: "[")), (.valueOrEnd, UInt8(ascii: "[")):
                if stack.isEmpty { isList = true }
                isContainer = true
                if stack.last?.isObject == false { listItems += 1 }
                stack.append((false, false))
                expect = .valueOrEnd
                index += 1
            case (.valueOrEnd, UInt8(ascii: "]")), (.keyOrEnd, UInt8(ascii: "}")):
                stack.removeLast()
                index += 1
                finishedValue()
            case (.key, UInt8(ascii: "\"")), (.keyOrEnd, UInt8(ascii: "\"")):
                guard skipText() else { outcome = index >= bytes.count && isCut ? .cut : .broken; return }
                expect = .colon
            case (.colon, UInt8(ascii: ":")):
                keys += 1
                if !stack[stack.count - 1].hasKey { objects += 1; stack[stack.count - 1].hasKey = true }
                index += 1
                expect = .value
            case (.value, _), (.valueOrEnd, _):
                // Do not suggest the tool for a single value, such as a word or a number.
                guard !stack.isEmpty else { return }
                if byte == UInt8(ascii: "\"") {
                    guard skipText() else { outcome = index >= bytes.count && isCut ? .cut : .broken; return }
                } else {
                    let start = index
                    while index < bytes.count, bytes[index] > 0x20, !",]}".utf8.contains(bytes[index]) { index += 1 }
                    if index == bytes.count && isCut { outcome = .cut; return }
                    let word = String(decoding: bytes[start..<index].prefix(400), as: UTF8.self)
                    guard ["true", "false", "null"].contains(word) || Self.isNumber(word) else { return }
                }
                if stack.last?.isObject == false { listItems += 1 }
                finishedValue()
            case (.commaOrEnd, UInt8(ascii: ",")):
                index += 1
                expect = stack[stack.count - 1].isObject ? .key : .value
            case (.commaOrEnd, UInt8(ascii: "}")) where stack[stack.count - 1].isObject,
                 (.commaOrEnd, UInt8(ascii: "]")) where !stack[stack.count - 1].isObject:
                stack.removeLast()
                index += 1
                finishedValue()
            default:
                return
            }
        }
        outcome = expect == .end ? .complete : isCut ? .cut : .broken
    }

    private static func isNumber(_ word: String) -> Bool {
        guard let first = word.utf8.first, first == 0x2D || (0x30...0x39).contains(first) else { return false }
        return word.utf8.allSatisfy { (0x30...0x39).contains($0) || "+-.eE".utf8.contains($0) }
    }
}

// MARK: YAML

/// Gives points for lines that can only be YAML. It stops at the first line that cannot be YAML.
/// "Note: buy milk" is valid YAML. Thus a small number of `Key: words` lines is not sufficient.
enum YAMLLook {
    static func score(_ bytes: [UInt8], isCut: Bool) -> Double {
        var lines = String(decoding: bytes, as: UTF8.self).split(omittingEmptySubsequences: false) { $0 == "\n" || $0 == "\r\n" }
            .map { $0.hasSuffix("\r") ? $0.dropLast() : $0 }
        if isCut { lines.removeLast() }

        var points = 0.0
        var tightKeys = 0
        var looseKeys = 0
        var started = false
        /// Lines with a larger indent than this belong to a `|` or `>` block.
        var blockIndent: Int?
        var openBrackets = 0
        var previous: (indent: Int, key: Key?, hasValue: Bool, isItem: Bool)?

        for line in lines.prefix(400) {
            let indent = line.prefix { $0 == " " }.count
            var rest = line.dropFirst(indent)
            if rest.allSatisfy(\.isWhitespace) { continue }
            if let block = blockIndent {
                if indent > block { continue }
                blockIndent = nil
            }
            if rest.hasPrefix("\t") { return 0 }
            if openBrackets > 0 {
                openBrackets += balance(rest)
                continue
            }
            if rest.hasPrefix("#") { continue }
            if !started {
                started = true
                // The JSON tool accepts this text.
                if rest.hasPrefix("{") || rest.hasPrefix("[") { return 0 }
                if rest.hasPrefix("%YAML") { points += 3; continue }
            }
            if indent == 0, rest == "---" || rest.hasPrefix("--- ") || rest == "..." {
                if rest != "..." { points += 2 }
                previous = nil
                continue
            }

            var column = indent
            var isItem = false
            while rest == "-" || rest.hasPrefix("- ") {
                isItem = true
                let spaces = rest.dropFirst().prefix { $0 == " " }.count
                column += 1 + spaces
                rest = rest.dropFirst(1 + spaces)
                if rest.isEmpty { break }
            }

            guard let key = Key(rest) else {
                if isItem {
                    guard !endsLikeCode(rest) else { return 0 }
                    // A list below a key, as in "ports:", "- 80".
                    if let parent = previous, let parentKey = parent.key, !parent.hasValue, !parent.isItem || column > parent.indent {
                        if parentKey.isTight && parentKey.startsLower && !rest.contains(" ") { points += 2 }
                    }
                    if rest.hasPrefix("[") || rest.hasPrefix("{") { openBrackets = max(balance(rest), 0) }
                    previous = (column, nil, true, true)
                    continue
                }
                // Text that continues from the line above.
                if let parent = previous, parent.hasValue, indent > parent.indent || parent.isItem && indent >= parent.indent, parent.key?.isTight != false, !endsLikeCode(rest) { continue }
                return 0
            }
            guard !key.looksLikeCode, !endsLikeCode(key.value) else { return 0 }
            if key.isTight { tightKeys += 1 } else { looseKeys += 1 }

            if let parent = previous, let parentKey = parent.key, !parent.hasValue, column > parent.indent, parentKey.isTight, key.isTight { points += 2 }
            if isItem, key.isTight, key.startsLower { points += 2 }

            let value = key.value
            if !value.isEmpty {
                if isBlockHeader(value) {
                    blockIndent = column
                    points += 1.5
                } else if key.isTight && key.startsLower {
                    points += isPlainWords(value) ? 0.25 : 1
                }
                if value.hasPrefix("[") || value.hasPrefix("{") { openBrackets = max(balance(value), 0) }
                if key.isTight, let first = value.first, "&*!".contains(first), value.count > 1 { points += 1 }
            }
            previous = (column, key, !value.isEmpty, isItem)
        }
        guard tightKeys > looseKeys * 2 else { return points >= 2 ? 0.3 : 0 }
        return points >= 3 ? 0.9 : points >= 2 ? 0.75 : tightKeys > 0 ? 0.2 : 0
    }

    private struct Key {
        let name: Substring
        let value: Substring
        /// One word, such as "apiVersion" but not "Things to buy".
        let isTight: Bool
        var startsLower: Bool {
            guard let first = name.first(where: { $0 != "\"" && $0 != "'" }) else { return false }
            return first.isLowercase || first.isNumber || "_$./<".contains(first)
        }
        var looksLikeCode: Bool { name.contains { "(){}[]=;`,\\|".contains($0) } || name.hasPrefix("**") || name.hasPrefix("//") }

        init?(_ text: Substring) {
            var end: Substring.Index?
            if let quote = text.first, quote == "\"" || quote == "'" {
                guard let close = text.dropFirst().firstIndex(of: quote) else { return nil }
                let after = text.index(after: close)
                guard after < text.endIndex, text[after] == ":" else { return nil }
                end = after
            } else {
                var index = text.startIndex
                while index < text.endIndex {
                    if text[index] == ":" {
                        let next = text.index(after: index)
                        if next == text.endIndex || text[next] == " " { end = index; break }
                    }
                    index = text.index(after: index)
                }
            }
            guard let end, end > text.startIndex else { return nil }
            name = text[..<end]
            var value = text[text.index(after: end)...].drop { $0 == " " }
            if value.hasPrefix("#") { value = "" } else if let comment = value.range(of: " #") { value = value[..<comment.lowerBound] }
            while value.last == " " { value = value.dropLast() }
            self.value = value
            isTight = name.first == "\"" || name.first == "'" || !name.contains(" ")
        }
    }

    private static func endsLikeCode(_ text: Substring) -> Bool {
        guard let last = text.last(where: { $0 != " " }) else { return false }
        return ";{(,\\".contains(last) && !text.hasPrefix("{") && !text.hasPrefix("[")
    }

    private static func isBlockHeader(_ value: Substring) -> Bool {
        (value.hasPrefix("|") || value.hasPrefix(">")) && value.count <= 3 && value.dropFirst().allSatisfy { "+-123456789".contains($0) }
    }

    /// Several words without quotes, as in a note from a person.
    private static func isPlainWords(_ value: Substring) -> Bool {
        guard let first = value.first, !"\"'[{&*!".contains(first) else { return false }
        return value.contains(" ")
    }

    private static func balance(_ text: Substring) -> Int {
        text.utf8.reduce(0) { $0 + ("[{".utf8.contains($1) ? 1 : "]}".utf8.contains($1) ? -1 : 0) }
    }
}
