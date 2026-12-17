import Core
import Foundation

/// The JSON formatter. It supplies pretty text, minified text, and errors that tell how to correct them.
enum JSONFormat {
    enum Mode: Hashable, Sendable { case pretty, minify }

    static func result(_ text: String, mode: Mode) -> TextToolResult {
        do {
            let value = try JSONValue(parsing: text)
            return .success(value.serialized(indent: mode == .pretty ? 2 : nil), note: note(for: value))
        } catch {
            let problem = explain(error, in: text)
            return .failure(problem.message, line: problem.line)
        }
    }

    static func note(for value: JSONValue) -> String {
        let size = switch value {
        case .object(let members): ", " + counted(members.count, "key")
        case .array(let values): ", " + counted(values.count, "item")
        default: ""
        }
        let repeated = repeatedKey(in: value).map { ". \(quoted($0)) is used twice in one object" } ?? ""
        return "Valid JSON" + size + repeated
    }

    /// The first key that occurs two times in the same object. JSON permits this, but most programs keep only one.
    static func repeatedKey(in value: JSONValue) -> String? {
        switch value {
        case .object(let members):
            var seen = Set<String>()
            for member in members where !seen.insert(member.key).inserted { return member.key }
            for member in members { if let key = repeatedKey(in: member.value) { return key } }
        case .array(let values):
            for value in values { if let key = repeatedKey(in: value) { return key } }
        default: break
        }
        return nil
    }

    // MARK: Errors

    struct Problem: Equatable { let message: String; let line: Int; let column: Int }

    /// Changes a parse error into "Line 4, column 3: add a comma before "retries"."
    static func explain(_ error: JSONParseError, in text: String) -> Problem {
        let bytes = Array(text.utf8)
        let position = offset(line: error.line, column: error.column, in: bytes)
        let hint = hint(for: error.message, at: position, in: bytes)
        let place = hint.position == position ? (error.line, error.column) : location(of: hint.position, in: bytes)
        return Problem(message: "Line \(place.0), column \(place.1): \(hint.text).", line: place.0, column: place.1)
    }

    static func offset(line: Int, column: Int, in bytes: [UInt8]) -> Int {
        var currentLine = 1
        var currentColumn = 1
        for (index, byte) in bytes.enumerated() {
            let startsCharacter = byte & 0xC0 != 0x80
            if startsCharacter && currentLine == line && currentColumn == column { return index }
            if byte == 0x0A { currentLine += 1; currentColumn = 1 } else if startsCharacter { currentColumn += 1 }
        }
        return bytes.count
    }

    static func location(of position: Int, in bytes: [UInt8]) -> (Int, Int) {
        var line = 1
        var column = 1
        for byte in bytes[..<min(position, bytes.count)] {
            if byte == 0x0A { line += 1; column = 1 } else if byte & 0xC0 != 0x80 { column += 1 }
        }
        return (line, column)
    }

    private struct Hint { let text: String; let position: Int }

    private static func hint(for message: String, at position: Int, in bytes: [UInt8]) -> Hint {
        func here(_ text: String) -> Hint { Hint(text: text, position: position) }
        let next: UInt8? = position < bytes.count ? bytes[position] : nil
        let previous = bytes[..<position].lastIndex { !isSpace($0) }
        let previousByte = previous.map { bytes[$0] }

        if next == nil, message.hasPrefix("Expected a comma") || message.hasPrefix("Expected a key") || message.hasPrefix("Expected a colon") || message.hasPrefix("Unexpected end") {
            if bytes.allSatisfy(isSpace) { return here("there is nothing here yet. Type or paste JSON") }
            let missing = missingClosers(in: bytes)
            if previousByte == UInt8(ascii: ":") { return here("the text ends before the value. Add it\(missing.isEmpty ? "" : ", then \(missing)")") }
            return here("the text ends too early" + (missing.isEmpty ? "" : ". Add \(missing) at the end"))
        }
        if startsComment(at: position, in: bytes) { return here("JSON cannot have comments. Remove this one") }
        if let quote = curlyQuote(at: position, in: bytes) { return here("replace the curly quote \(quote) with a straight \"") }
        if next == 0xC2, position + 1 < bytes.count, bytes[position + 1] == 0xA0 {
            return here("there is an invisible non-breaking space here. Replace it with a normal space")
        }

        switch message {
        case "Expected a comma or }", "Expected a comma or ]":
            let isObject = message.hasSuffix("}")
            guard let next else { break }
            if next == UInt8(ascii: "}") { return here("close the list with ] before this }") }
            if next == UInt8(ascii: "]") { return here("close the object with } before this ]") }
            if previousByte == UInt8(ascii: "\""), previous == position - 1, isLetter(next) {
                return here("add a backslash before quotes inside text, as in \\\"")
            }
            if next == UInt8(ascii: ":") {
                return here(isObject ? "put this value in double quotes, or remove the second colon" : "a list cannot hold keys. Use { } instead of [ ]")
            }
            if next == UInt8(ascii: ";") { return here("use a comma instead of the semicolon") }
            if next == UInt8(ascii: "\"") { return here("add a comma before \(tokenText(at: position, in: bytes))") }
            if isObject, previousByte.map(isDigit) == true, previous == position - 1 {
                return here("put this value in double quotes. Numbers cannot contain \(tokenText(at: position, in: bytes))")
            }
            return here("add a comma before \(tokenText(at: position, in: bytes))")
        case "Expected a key in double quotes":
            if next == UInt8(ascii: "}"), previousByte == UInt8(ascii: ","), let previous {
                return Hint(text: "remove this comma. Nothing comes after it", position: previous)
            }
            if next == UInt8(ascii: ",") { return here("remove this extra comma") }
            if next == UInt8(ascii: "'") { return here("use double quotes instead of single quotes") }
            return here("put double quotes around the key \(tokenText(at: position, in: bytes))")
        case "Expected a colon after the key":
            if next == UInt8(ascii: "=") { return here("use a colon instead of =") }
            return here("add a colon after the key")
        case "Expected a value":
            guard let next else { break }
            if next == UInt8(ascii: "]") || next == UInt8(ascii: "}"), previousByte == UInt8(ascii: ","), let previous {
                return Hint(text: "remove this comma. Nothing comes after it", position: previous)
            }
            if next == UInt8(ascii: "'") { return here("use double quotes instead of single quotes") }
            if next == UInt8(ascii: ","), previousByte == UInt8(ascii: ",") || previousByte == UInt8(ascii: "[") {
                return here("remove this extra comma")
            }
            if next == UInt8(ascii: ",") || next == UInt8(ascii: "}") || next == UInt8(ascii: "]") {
                return here("add the missing value before this \(Character(Unicode.Scalar(next)))")
            }
            let word = word(at: position, in: bytes)
            switch word.lowercased() {
            case "true", "false", "null": return here("write \(word.lowercased()) in lower case")
            case "none", "nil", "undefined", "nan": return here("JSON has no \(word). Use null")
            case "infinity": return here("JSON has no Infinity. Use null or text")
            default: break
            }
            if next == UInt8(ascii: "+") { return here("remove the + before the number") }
            if next == UInt8(ascii: "."), position + 1 < bytes.count, isDigit(bytes[position + 1]) {
                return here("add a 0 before the decimal point")
            }
            if !word.isEmpty { return here("put double quotes around \(shortened(word))") }
            return here("expected a value here, not \(tokenText(at: position, in: bytes))")
        case "Unexpected text after the end of the JSON":
            if next == UInt8(ascii: "{") || next == UInt8(ascii: "[") {
                return here("a second JSON value starts here. Put the values in [ ] with commas between them")
            }
            if next == UInt8(ascii: "}") || next == UInt8(ascii: "]") {
                return here("remove this extra \(Character(Unicode.Scalar(next!)))")
            }
            if next == UInt8(ascii: ",") || next == UInt8(ascii: ";") { return here("remove everything after the end of the JSON") }
            if bytes.first.map(isLetter) == true || bytes.first == UInt8(ascii: "\"") {
                return here("the JSON ended before this. Wrap it in { } if these are keys and values")
            }
            return here("the JSON ended before this. Remove the rest")
        case "Line breaks and control characters must be escaped in text":
            if next == 0x09 { return here("write \\t instead of a tab inside text") }
            if next == 0x0A || next == 0x0D { return here("close the text with \" before the line ends, or write \\n for a line break") }
            return here("there is an invisible control character here. Remove it")
        case "Text is missing its closing quote": return here("this text has no closing \"")
        case "Unknown escape": return here("write \\\\ for a backslash")
        case "Numbers cannot start with 0": return here("remove the 0 at the start of the number, or put it in double quotes")
        case "Expected a digit after the decimal point": return here("add a digit after the decimal point")
        case "Expected a digit": return here("add a digit after the minus sign")
        case "Nested too deeply": return here("this is nested too deeply to format. The limit is 128 levels")
        default: break
        }
        return here(message.prefix(1).lowercased() + message.dropFirst())
    }

    /// The characters that close all open parts at the end, such as "] and }".
    private static func missingClosers(in bytes: [UInt8]) -> String {
        var open: [String] = []
        var isInText = false
        var index = 0
        while index < bytes.count {
            let byte = bytes[index]
            if isInText {
                if byte == UInt8(ascii: "\\") { index += 1 } else if byte == UInt8(ascii: "\"") { isInText = false }
            } else {
                switch byte {
                case UInt8(ascii: "\""): isInText = true
                case UInt8(ascii: "{"): open.append("}")
                case UInt8(ascii: "["): open.append("]")
                case UInt8(ascii: "}"), UInt8(ascii: "]"): _ = open.popLast()
                default: break
                }
            }
            index += 1
        }
        return open.count > 6 ? "the \(open.count) missing closing brackets" : open.reversed().joined(separator: " ")
    }

    /// The word or text at a position, made shorter for a message. It always has quotes around it.
    private static func tokenText(at position: Int, in bytes: [UInt8]) -> String {
        if bytes[position] == UInt8(ascii: "\"") {
            let content = bytes[(position + 1)...].prefix(60).prefix { $0 != UInt8(ascii: "\"") && $0 != 0x0A }
            return quoted(shorten(String(decoding: content, as: UTF8.self)))
        }
        let word = word(at: position, in: bytes)
        if !word.isEmpty { return quoted(shorten(word)) }
        let character = String(decoding: bytes[position...].prefix(4), as: UTF8.self).prefix(1)
        return quoted(String(character))
    }

    private static func word(at position: Int, in bytes: [UInt8]) -> String {
        String(decoding: bytes[position...].prefix(60).prefix { isLetter($0) || isDigit($0) || "-._".utf8.contains($0) }, as: UTF8.self)
    }

    private static func shortened(_ text: String) -> String { quoted(shorten(text)) }
    private static func shorten(_ text: String) -> String { text.count > 24 ? text.prefix(23) + "…" : text }
    static func quoted(_ text: String) -> String { "\"\(text)\"" }

    private static func startsComment(at position: Int, in bytes: [UInt8]) -> Bool {
        guard position < bytes.count else { return false }
        if bytes[position] == UInt8(ascii: "#") { return true }
        return bytes[position] == UInt8(ascii: "/") && position + 1 < bytes.count
            && (bytes[position + 1] == UInt8(ascii: "/") || bytes[position + 1] == UInt8(ascii: "*"))
    }

    private static func curlyQuote(at position: Int, in bytes: [UInt8]) -> String? {
        let slice = Array(bytes[min(position, bytes.count)...].prefix(3))
        for quote in ["“", "”", "‘", "’"] where Array(quote.utf8) == slice { return quote }
        return nil
    }

    private static func isSpace(_ byte: UInt8) -> Bool { byte == 0x20 || (0x09...0x0D).contains(byte) }
    private static func isDigit(_ byte: UInt8) -> Bool { (0x30...0x39).contains(byte) }
    private static func isLetter(_ byte: UInt8) -> Bool { (0x41...0x5A).contains(byte & 0xDF) || byte >= 0x80 || byte == 0x5F }
}
