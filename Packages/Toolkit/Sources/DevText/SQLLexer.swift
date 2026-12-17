import Foundation

struct SQLToken: Equatable {
    enum Kind { case word, number, string, quotedName, lineComment, blockComment, symbol, verbatim }
    var kind: Kind
    /// The bytes of the source. Only the case of keywords can change.
    var range: Range<Int>
    var spaceBefore: Bool
    var newlineBefore: Bool
}

/// Divides SQL of all dialects into tokens.
///
/// Databases read some characters differently. 'it\'s' is one string in MySQL, but a string without an end in
/// Postgres. For these characters, this reads the text in the two ways. If the two results are possible but
/// different, all text after that point becomes one `verbatim` token. Thus the layout cannot change it by mistake.
struct SQLLexer {
    struct Output {
        var tokens: [SQLToken]
        /// The start of a string, name or comment that has no end.
        var unclosed: Int?
        /// The results are different after this point. Thus the other text is one token.
        var ambiguousFrom: Int?
    }

    private struct Reading: Equatable { var backslashEscapes: Bool; var tripleQuotes: Bool }

    static func tokens(of bytes: [UInt8]) -> Output {
        var hasBackslashQuote = false
        var hasTripleQuote = false
        for index in bytes.indices.dropFirst() where bytes[index] == 0x27 || bytes[index] == 0x22 {
            if bytes[index - 1] == 0x5C { hasBackslashQuote = true }
            if index > 1, bytes[index - 1] == bytes[index], bytes[index - 2] == bytes[index] { hasTripleQuote = true }
        }
        var readings = [Reading(backslashEscapes: false, tripleQuotes: false)]
        if hasBackslashQuote { readings.append(Reading(backslashEscapes: true, tripleQuotes: false)) }
        if hasTripleQuote { readings += readings.map { Reading(backslashEscapes: $0.backslashEscapes, tripleQuotes: true) } }

        let all = readings.map { reading in
            var lexer = SQLLexer(bytes: bytes, reading: reading)
            return lexer.run()
        }
        let closed = all.filter { $0.unclosed == nil }
        let candidates = closed.isEmpty ? all : closed
        var result = candidates[0]
        var agreed = result.tokens.count
        for other in candidates.dropFirst() {
            agreed = min(agreed, zip(result.tokens, other.tokens).prefix { $0 == $1 }.count)
        }
        guard candidates.contains(where: { $0.tokens.count != agreed }) else { return result }
        // There is a difference after `agreed` tokens.
        let starts = candidates.compactMap { $0.tokens.count > agreed ? $0.tokens[agreed] : nil }
        guard var rest = starts.min(by: { $0.range.lowerBound < $1.range.lowerBound }) else { return result }
        rest.kind = .verbatim
        rest.range = rest.range.lowerBound..<bytes.count
        result.tokens = Array(result.tokens.prefix(agreed)) + [rest]
        result.ambiguousFrom = rest.range.lowerBound
        return result
    }

    private let bytes: [UInt8]
    private let reading: Reading
    private var index = 0
    private var tokens: [SQLToken] = []
    private var unclosed: Int?
    /// After `DELIMITER $$` in MySQL, `$$` ends a statement. It does not start a string.
    private var hasDollarDelimiter = false
    /// End markers that do not occur in the text after this point. Thus this searches for each marker only one time.
    private var missingEndings = Set<UInt8>()

    private init(bytes: [UInt8], reading: Reading) {
        self.bytes = bytes
        self.reading = reading
    }

    // MARK: Reading

    private func byte(_ offset: Int = 0) -> UInt8? { index + offset < bytes.count ? bytes[index + offset] : nil }

    private mutating func run() -> Output {
        while true {
            let gap = index
            while let next = byte(), Self.isSpace(next) { index += 1 }
            guard let next = byte() else { break }
            let space = index > gap
            let newline = bytes[gap..<index].contains(0x0A)
            let isLineStart = gap == 0 || newline
            let start = index
            let kind = readToken(next, isLineStart: isLineStart, spaceBefore: space || start == 0)
            tokens.append(SQLToken(kind: kind, range: start..<index, spaceBefore: space, newlineBefore: newline))
            if kind == .symbol, next == UInt8(ascii: ";"), isCopyFromInput() { readCopyData() }
        }
        return Output(tokens: tokens, unclosed: unclosed)
    }

    private mutating func readToken(_ next: UInt8, isLineStart: Bool, spaceBefore: Bool) -> SQLToken.Kind {
        if isLineStart, isClientCommand(next) {
            let start = index
            readLine()
            let parts = Self.lowercased(bytes[start..<index]).split(whereSeparator: \.isWhitespace)
            if parts.first == "delimiter" { hasDollarDelimiter = parts.last == "$$" }
            return .verbatim
        }
        switch next {
        case UInt8(ascii: "'"):
            readQuoted(next, backslashEscapes: reading.backslashEscapes)
            return .string
        case UInt8(ascii: "\""), UInt8(ascii: "`"):
            readQuoted(next, backslashEscapes: next == UInt8(ascii: "\"") && reading.backslashEscapes)
            return .quotedName
        case UInt8(ascii: "["):
            return readBracket(spaceBefore: spaceBefore)
        case UInt8(ascii: "$") where hasDollarDelimiter && byte(1) == next:
            index += 2
            return .symbol
        case UInt8(ascii: "$"):
            if readDollarQuote() { return .string }
            index += 1
            while let next = byte(), Self.isWord(next) { index += 1 }
            return .word
        case UInt8(ascii: "-") where byte(1) == UInt8(ascii: "-"):
            readLine()
            return .lineComment
        case UInt8(ascii: "\\") where isLineStart:
            readLine()
            return .verbatim
        case UInt8(ascii: "#") where isHashComment(spaceBefore: spaceBefore):
            readLine()
            return .lineComment
        case UInt8(ascii: "/") where byte(1) == UInt8(ascii: "*"):
            readBlockComment()
            return .blockComment
        case UInt8(ascii: "{") where [UInt8(ascii: "{"), UInt8(ascii: "%"), UInt8(ascii: "#")].contains(byte(1)):
            if readTemplate() { return .verbatim }
            index += 1
            return .symbol
        case _ where Self.isDigit(next), UInt8(ascii: ".") where byte(1).map(Self.isDigit) == true && !previousIsName:
            readNumber()
            return .number
        case _ where Self.isWord(next), UInt8(ascii: "#"):
            return readWord()
        case _ where Self.isOperator(next):
            index += 1
            while let next = byte(), Self.isOperator(next) {
                if next == UInt8(ascii: "-") && byte(1) == next { break }
                if next == UInt8(ascii: "/") && byte(1) == UInt8(ascii: "*") { break }
                index += 1
            }
            return .symbol
        default:
            index += 1
            return .symbol
        }
    }

    /// Commands that operate only on their own line: `GO 5`, `DELIMITER //` and `.mode csv`.
    private func isClientCommand(_ next: UInt8) -> Bool {
        let letter = next & 0xDF
        guard next == UInt8(ascii: ".") || letter == UInt8(ascii: "G") || letter == UInt8(ascii: "D") else { return false }
        let line = Self.lowercased(bytes[index..<min(bytes.count, index + 200)].prefix { $0 != 0x0A })
        let parts = line.split(whereSeparator: \.isWhitespace)
        if next == UInt8(ascii: ".") {
            let last = tokens.last { $0.kind != .lineComment && $0.kind != .blockComment }
            let isStart = last.map { $0.kind == .verbatim || $0.kind == .symbol && bytes[$0.range.lowerBound] == UInt8(ascii: ";") } ?? true
            return isStart && byte(1).map { (0x61...0x7A).contains($0) } == true
        }
        guard parts.count == 2 else { return false }
        return parts[0] == "go" && parts[1].allSatisfy(\.isNumber) || parts[0] == "delimiter" && Self.isDelimiter(parts[1])
    }

    /// Only signs, such as `//`, `$$` or `;`. `DELIMITER ',';` is a part of COPY in Postgres.
    private static func isDelimiter(_ text: Substring) -> Bool { text.count <= 4 && text.allSatisfy { "/$;|#@!%^&*~\\-+=".contains($0) } }

    private var previousIsName: Bool {
        guard let last = tokens.last, last.range.upperBound == index else { return false }
        return last.kind == .word || last.kind == .quotedName
    }

    private mutating func readQuoted(_ quote: UInt8, backslashEscapes: Bool) {
        let start = index
        if reading.tripleQuotes, quote != UInt8(ascii: "`"), byte(1) == quote, byte(2) == quote {
            index += 3
            while index < bytes.count {
                if bytes[index] == UInt8(ascii: "\\"), backslashEscapes { index += 2; continue }
                if bytes[index] == quote, byte(1) == quote, byte(2) == quote { index += 3; return }
                index += 1
            }
        } else {
            index += 1
            while index < bytes.count {
                if bytes[index] == UInt8(ascii: "\\"), backslashEscapes { index += 2; continue }
                if bytes[index] == quote {
                    guard byte(1) == quote else { index += 1; return }
                    index += 1
                }
                index += 1
            }
        }
        index = bytes.count
        if unclosed == nil { unclosed = start }
    }

    /// `[name]` in SQL Server, or the index in `list[1]`. Each stays as one token, if there are no quotes in it.
    private mutating func readBracket(spaceBefore: Bool) -> SQLToken.Kind {
        var end = index + 1
        var hasQuote = false
        var hasInner = false
        let limit = min(bytes.count, index + 512)
        while end < limit, bytes[end] != 0x0A {
            let next = bytes[end]
            if next == UInt8(ascii: "]") {
                guard !hasInner, end + 1 < bytes.count, bytes[end + 1] == next else { break }
                end += 1
            }
            if next == UInt8(ascii: "'") || next == UInt8(ascii: "\"") || next == UInt8(ascii: "`") { hasQuote = true }
            if next == UInt8(ascii: "[") { hasInner = true }
            end += 1
        }
        let isClosed = end < limit && bytes[end] == UInt8(ascii: "]")
        // A quote is part of a name in [it's], but it starts a string in ARRAY['a', 'b'].
        let isList = hasQuote && (isAfterArray || !spaceBefore && previousIsName || bytes[index + 1] == UInt8(ascii: "'"))
        guard isClosed, !isList else { index += 1; return .symbol }
        index = end + 1
        return .quotedName
    }

    private var isAfterArray: Bool {
        guard let last = tokens.last, last.kind == .word else { return false }
        return Self.lowercased(bytes[last.range]) == "array"
    }

    /// Postgres `$$ … $$` and `$tag$ … $tag$`.
    private mutating func readDollarQuote() -> Bool {
        var end = index + 1
        while end < bytes.count, Self.isWord(bytes[end]), bytes[end] != UInt8(ascii: "$") { end += 1 }
        guard end < bytes.count, bytes[end] == UInt8(ascii: "$") else { return false }
        if end > index + 1, Self.isDigit(bytes[index + 1]) { return false }
        let start = index
        let tag = Array(bytes[index...end])
        index = end + 1
        while index < bytes.count {
            if bytes[index] == UInt8(ascii: "$"), bytes[index...].starts(with: tag) { index += tag.count; return true }
            index += 1
        }
        if unclosed == nil { unclosed = start }
        return true
    }

    private mutating func readLine() {
        while let next = byte(), next != 0x0A { index += 1 }
        while index > 0, Self.isSpace(bytes[index - 1]) { index -= 1 }
    }

    /// `#` starts a comment in MySQL. It is an operator in Postgres, and part of a table name in SQL Server.
    private func isHashComment(spaceBefore: Bool) -> Bool {
        guard spaceBefore, let next = byte(1) else { return spaceBefore }
        if next == UInt8(ascii: ">") || next == UInt8(ascii: "-") || next == UInt8(ascii: "=") { return false }
        guard Self.isWord(next) || next == UInt8(ascii: "#") else { return true }
        guard let last = tokens.last, last.kind == .word else { return true }
        return !["from", "into", "join", "table", "update", "exists", "on"].contains(Self.lowercased(bytes[last.range]))
    }

    /// Postgres permits comments in comments, but MySQL does not. This uses them only when each inner comment has an
    /// end.
    private mutating func readBlockComment() {
        let start = index
        var depth = 0
        var firstEnd: Int?
        var position = index
        while position + 1 < bytes.count {
            if bytes[position] == UInt8(ascii: "/"), bytes[position + 1] == UInt8(ascii: "*") {
                // Without this limit, the code would read a file with many open comments again and again.
                if depth > 0, firstEnd != nil, position - start > 1_000_000 { break }
                depth += 1
                position += 2
            } else if bytes[position] == UInt8(ascii: "*"), bytes[position + 1] == UInt8(ascii: "/") {
                depth -= 1
                position += 2
                if firstEnd == nil { firstEnd = position }
                if depth == 0 { index = position; return }
            } else {
                position += 1
            }
        }
        if let firstEnd { index = firstEnd; return }
        index = bytes.count
        if unclosed == nil { unclosed = start }
    }

    /// `{{ … }}`, `{% … %}` and `{# … #}`, which dbt uses.
    private mutating func readTemplate() -> Bool {
        let opener = bytes[index + 1]
        let closer = opener == UInt8(ascii: "{") ? UInt8(ascii: "}") : opener
        guard !missingEndings.contains(closer) else { return false }
        var end = index + 2
        while end + 1 < bytes.count {
            if bytes[end] == closer, bytes[end + 1] == UInt8(ascii: "}") { index = end + 2; return true }
            end += 1
        }
        missingEndings.insert(closer)
        return false
    }

    private mutating func readNumber() {
        while let next = byte() {
            if Self.isWord(next) || next == UInt8(ascii: ".") {
                index += 1
                let isExponent = next | 0x20 == UInt8(ascii: "e") && byte(1).map(Self.isDigit) == true
                if isExponent, byte() == UInt8(ascii: "+") || byte() == UInt8(ascii: "-") { index += 1 }
            } else {
                return
            }
        }
    }

    private mutating func readWord() -> SQLToken.Kind {
        let start = index
        index += 1
        while let next = byte(), Self.isWord(next) || next == UInt8(ascii: "#") { index += 1 }
        // E'…', N'…' and similar. The prefix is part of the string.
        guard byte() == UInt8(ascii: "'") || byte() == UInt8(ascii: "\"") || byte() == UInt8(ascii: "&"), index - start <= 12 else { return .word }
        let prefix = Self.lowercased(bytes[start..<index])
        if prefix == "u", byte() == UInt8(ascii: "&"), let quote = byte(1), quote == UInt8(ascii: "'") || quote == UInt8(ascii: "\"") {
            index += 1
            readQuoted(quote, backslashEscapes: false)
            return quote == UInt8(ascii: "'") ? .string : .quotedName
        }
        guard byte() != UInt8(ascii: "&") else { return .word }
        if (prefix == "q" || prefix == "nq"), byte() == UInt8(ascii: "'"), readOracleQuote(from: start) { return .string }
        if prefix == "e", byte() == UInt8(ascii: "'") {
            readQuoted(UInt8(ascii: "'"), backslashEscapes: true)
            return .string
        }
        if ["n", "b", "x", "r", "rb", "br"].contains(prefix) || prefix.hasPrefix("_"), let quote = byte() {
            readQuoted(quote, backslashEscapes: reading.backslashEscapes)
            return .string
        }
        return .word
    }

    /// Oracle: q'[it's]'. This reads it in this way only if it has an end.
    private mutating func readOracleQuote(from start: Int) -> Bool {
        guard let opener = byte(1), !Self.isSpace(opener), opener != UInt8(ascii: "'") else { return false }
        let pairs: [UInt8: UInt8] = [0x5B: 0x5D, 0x7B: 0x7D, 0x28: 0x29, 0x3C: 0x3E]
        let closer = pairs[opener] ?? opener
        // The high bit shows the difference from template ends, because no ASCII end character has it.
        guard opener < 0x80, !missingEndings.contains(closer | 0x80) else { return false }
        var end = index + 2
        while end + 1 < bytes.count {
            if bytes[end] == closer, bytes[end + 1] == UInt8(ascii: "'") { index = end + 2; return true }
            end += 1
        }
        missingEndings.insert(closer | 0x80)
        return false
    }

    /// pg_dump writes rows of data with tabs after `COPY … FROM stdin;`, until a line with `\.`
    private func isCopyFromInput() -> Bool {
        guard tokens.count > 3 else { return false }
        let rest = bytes[index...].drop { $0 == 0x20 || $0 == 0x09 || $0 == 0x0D }
        guard rest.first == 0x0A else { return false }
        for token in tokens.dropLast().reversed().prefix(40) {
            if token.kind == .symbol, bytes[token.range.lowerBound] == UInt8(ascii: ";") { return false }
            if token.kind == .word, Self.lowercased(bytes[token.range]) == "stdin" { return true }
        }
        return false
    }

    private mutating func readCopyData() {
        while let next = byte(), next != 0x0A { index += 1 }
        index += 1
        let start = index
        while index < bytes.count {
            let lineStart = index
            while let next = byte(), next != 0x0A { index += 1 }
            let line = bytes[lineStart..<index]
            if line.elementsEqual("\\.".utf8) || line.elementsEqual("\\.\r".utf8) { break }
            if index < bytes.count { index += 1 }
        }
        if index > start { tokens.append(SQLToken(kind: .verbatim, range: start..<index, spaceBefore: true, newlineBefore: true)) }
    }

    // MARK: Bytes

    static func lowercased(_ bytes: ArraySlice<UInt8>) -> String {
        String(decoding: bytes.map { (0x41...0x5A).contains($0) ? $0 | 0x20 : $0 }, as: UTF8.self)
    }

    static func isSpace(_ byte: UInt8) -> Bool { byte == 0x20 || (0x09...0x0D).contains(byte) }
    static func isDigit(_ byte: UInt8) -> Bool { (0x30...0x39).contains(byte) }
    static func isWord(_ byte: UInt8) -> Bool {
        (0x41...0x5A).contains(byte & 0xDF) || isDigit(byte) || byte == 0x5F || byte == 0x24 || byte >= 0x80
    }
    private static let operators = Set("+-*/<>=~!@%^&|?:#".utf8)
    static func isOperator(_ byte: UInt8) -> Bool { operators.contains(byte) }
}
