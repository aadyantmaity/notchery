import Core
import Foundation
import Yams

/// Changes YAML into JSON. It keeps the sequence of keys and the digits of numbers.
///
/// Older tools read plain values in different ways. This follows YAML 1.2:
/// - Only true and false are booleans. yes, no, on and off stay text. Thus the country code NO is safe.
/// - 0123 stays text. It is 83 in YAML 1.1 and 123 in YAML 1.2, and it is frequently a postcode or an id.
/// - 1_000, 12:30:45 and 0b101 stay text. 0x1F and 0o17 become decimal.
/// - Dates stay text, because JSON has no dates.
/// - .inf and .nan stay text, because JSON cannot contain them.
/// The note gives examples of the values that stayed text.
enum YAMLToJSON {
    /// The space for the data that aliases add to the size of the input.
    static let maximumExpansion = 10_000_000
    static let maximumDepth = 128

    struct Failure: Error { let message: String; var line: Int? }

    static func result(_ text: String) -> TextToolResult {
        do {
            let (value, note) = try convert(text)
            return .success(value.serialized(), note: note)
        } catch let failure as Failure {
            return .failure(failure.line.map { "Line \($0): \(failure.message)." } ?? failure.message.prefix(1).uppercased() + failure.message.dropFirst() + ".", line: failure.line)
        } catch let error as YamlError {
            return explain(error, in: text)
        } catch {
            return .failure(error.localizedDescription)
        }
    }

    static func convert(_ text: String) throws -> (value: JSONValue, note: String) {
        guard !text.allSatisfy(\.isWhitespace) else { throw Failure(message: "there is nothing here yet. Type or paste YAML") }
        guard !couldHashForever(text) else {
            throw Failure(message: "this uses many aliases together with keys that are lists or objects. JSON keys must be text")
        }
        // There are no resolver rules, because they are slow and follow YAML 1.1.
        let parser = try Parser(yaml: text, resolver: .basic, encoding: .utf8)
        var converter = Converter(budget: text.utf8.count + maximumExpansion)
        var documents: [JSONValue] = []
        var emptyDocuments = 0
        while let root = try parser.nextRoot() {
            if case .scalar(let scalar) = root, scalar.string.isEmpty, scalar.style == .plain || scalar.style == .any {
                emptyDocuments += 1
                continue
            }
            documents.append(try converter.value(of: root, depth: 0))
        }
        if documents.isEmpty {
            guard emptyDocuments > 0 else { throw Failure(message: "there are only comments here, so there is nothing to convert") }
            documents = [.null]
            emptyDocuments = 0
        }
        var notes: [String] = []
        if documents.count > 1 { notes.append("\(documents.count) documents, put in one list") } else { notes.append("Valid YAML") }
        if emptyDocuments > 0, documents.count > 1 { notes.append("Left out \(counted(emptyDocuments, "empty document"))") }
        if !converter.keptAsText.isEmpty { notes.append("Kept as text: " + converter.keptAsText.joined(separator: ", ")) }
        if let tag = converter.droppedTag { notes.append("Left out tags such as \(tag)") }
        return (documents.count == 1 ? documents[0] : .array(documents), notes.joined(separator: ". "))
    }

    // MARK: Values

    enum Plain: Equatable {
        case value(JSONValue)
        /// Text that some YAML tools read as a different type.
        case ambiguous
        case text
    }

    /// The meaning of a value without quotes.
    static func plain(_ text: String) -> Plain {
        switch text {
        case "", "~", "null", "Null", "NULL": return .value(.null)
        case "true", "True", "TRUE": return .value(.bool(true))
        case "false", "False", "FALSE": return .value(.bool(false))
        case "yes", "Yes", "YES", "no", "No", "NO", "on", "On", "ON", "off", "Off", "OFF", "y", "Y", "n", "N": return .ambiguous
        case ".inf", ".Inf", ".INF", "+.inf", "+.Inf", "+.INF", "-.inf", "-.Inf", "-.INF", ".nan", ".NaN", ".NAN": return .ambiguous
        default: break
        }
        let bytes = Array(text.utf8)
        guard let first = bytes.first, isDigit(first) || first == 0x2B || first == 0x2D || first == 0x2E else { return .text }

        if bytes.count > 2, first == 0x30, let radix = [0x78: 16, 0x6F: 8][Int(bytes[1])] {
            let digits = bytes[2...]
            guard digits.allSatisfy({ Character(Unicode.Scalar($0)).hexDigitValue.map { $0 < radix } ?? false }) else { return .text }
            return .value(.number(decimal(digits, radix: radix)))
        }

        var index = 0
        var sign = ""
        if first == 0x2B || first == 0x2D { index = 1; if first == 0x2D { sign = "-" } }
        func digits() -> String {
            let start = index
            while index < bytes.count, isDigit(bytes[index]) { index += 1 }
            return String(decoding: bytes[start..<index], as: UTF8.self)
        }
        let whole = digits()
        var fraction: String?
        if index < bytes.count, bytes[index] == 0x2E { index += 1; fraction = digits() }
        guard !whole.isEmpty || !(fraction ?? "").isEmpty else { return .text }
        var exponent = ""
        if index < bytes.count, bytes[index] | 0x20 == 0x65 {
            exponent = String(decoding: [bytes[index]], as: UTF8.self)
            index += 1
            if index < bytes.count, bytes[index] == 0x2B || bytes[index] == 0x2D {
                exponent += String(decoding: [bytes[index]], as: UTF8.self)
                index += 1
            }
            let power = digits()
            guard !power.isEmpty else { return .text }
            exponent += power
        }
        guard index == bytes.count else { return looksLikeOldNumber(bytes) ? .ambiguous : .text }
        if whole.count > 1, whole.hasPrefix("0") { return .ambiguous }
        var number = sign + (whole.isEmpty ? "0" : whole)
        if let fraction { number += "." + (fraction.isEmpty ? "0" : fraction) }
        return .value(.number(number + exponent))
    }

    /// 1_000, 0b101 and 12:30:45 are numbers only in YAML 1.1.
    private static func looksLikeOldNumber(_ bytes: [UInt8]) -> Bool {
        let unsigned = bytes.first == 0x2B || bytes.first == 0x2D ? bytes.dropFirst() : bytes[...]
        guard let first = unsigned.first, isDigit(first) else { return false }
        if unsigned.starts(with: "0b".utf8) { return unsigned.count > 2 && unsigned.dropFirst(2).allSatisfy { $0 == 0x30 || $0 == 0x31 || $0 == 0x5F } }
        if unsigned.contains(0x5F) { return unsigned.allSatisfy { isDigit($0) || $0 == 0x5F || $0 == 0x2E } }
        return unsigned.contains(0x3A) && unsigned.last != 0x3A && unsigned.allSatisfy { isDigit($0) || $0 == 0x3A || $0 == 0x2E }
    }

    /// The number of digits has no limit. Thus long hex ids are exact.
    private static func decimal(_ digits: ArraySlice<UInt8>, radix: Int) -> String {
        if let small = UInt64(String(decoding: digits, as: UTF8.self), radix: radix) { return String(small) }
        var result: [Int] = [0] // Nine decimal digits each, lowest first.
        for digit in digits {
            var carry = Character(Unicode.Scalar(digit)).hexDigitValue ?? 0
            for index in result.indices {
                let next = result[index] * radix + carry
                result[index] = next % 1_000_000_000
                carry = next / 1_000_000_000
            }
            if carry > 0 { result.append(carry) }
        }
        return String(result.last!) + result.dropLast().reversed().map { String(String($0 + 1_000_000_000).dropFirst()) }.joined()
    }

    private static func isDigit(_ byte: UInt8) -> Bool { (0x30...0x39).contains(byte) }

    // MARK: Structure

    private struct Converter {
        var budget: Int
        var keptAsText: [String] = []
        var droppedTag: String?

        mutating func value(of node: Node, depth: Int) throws -> JSONValue {
            let line = node.mark?.line
            guard depth < maximumDepth else { throw Failure(message: "this is nested too deeply. The limit is \(maximumDepth) levels", line: line) }
            switch node {
            case .scalar(let scalar):
                try spend(scalar.string.utf8.count + 1)
                return try self.scalar(scalar)
            case .sequence(let sequence):
                try spend(1)
                noteTag(sequence.tag)
                return .array(try sequence.map { try value(of: $0, depth: depth + 1) })
            case .mapping(let mapping):
                try spend(1)
                noteTag(mapping.tag)
                return .object(try members(of: mapping, depth: depth))
            case .alias:
                throw Failure(message: "this alias could not be followed", line: line)
            }
        }

        /// `<<` adds the keys of a different object. The keys in the object have priority in all sequences.
        private mutating func members(of mapping: Node.Mapping, depth: Int) throws -> [JSONValue.Member] {
            var own = Set<String>()
            for (key, _) in mapping where !isMerge(key) {
                let name = try self.key(key)
                guard own.insert(name).inserted else {
                    throw Failure(message: "the key \(JSONFormat.quoted(name)) is used twice in the same object. Rename or remove one", line: key.mark?.line)
                }
            }
            var output: [JSONValue.Member] = []
            for (key, node) in mapping {
                guard isMerge(key) else {
                    let name = try self.key(key)
                    try spend(name.utf8.count + 1)
                    output.append(.init(name, try value(of: node, depth: depth + 1)))
                    continue
                }
                let sources: [Node] = if case .sequence(let sequence) = node { Array(sequence) } else { [node] }
                for source in sources {
                    guard case .mapping(let other) = source else {
                        throw Failure(message: "<< needs an object, or a list of objects", line: key.mark?.line)
                    }
                    guard depth + 1 < maximumDepth else {
                        throw Failure(message: "this is nested too deeply. The limit is \(maximumDepth) levels", line: key.mark?.line)
                    }
                    try spend(1)
                    for member in try members(of: other, depth: depth + 1) where own.insert(member.key).inserted {
                        output.append(member)
                    }
                }
            }
            return output
        }

        private func isMerge(_ key: Node) -> Bool {
            guard case .scalar(let scalar) = key else { return false }
            return scalar.string == "<<" && (scalar.style == .plain || scalar.style == .any)
        }

        private func key(_ node: Node) throws -> String {
            guard case .scalar(let scalar) = node else {
                throw Failure(message: "this key is a list or an object. JSON keys must be text", line: node.mark?.line)
            }
            return scalar.string
        }

        private mutating func scalar(_ scalar: Node.Scalar) throws -> JSONValue {
            let text = scalar.string
            let tag = scalar.tag.description
            func mustBe(_ what: String) -> Failure {
                Failure(message: "\(JSONFormat.quoted(String(text.prefix(24)))) is tagged as \(what), but is not one", line: scalar.mark?.line)
            }
            switch tag {
            case "tag:yaml.org,2002:str", "!": return .string(text)
            case "tag:yaml.org,2002:null": return .null
            case "tag:yaml.org,2002:bool":
                switch text.lowercased() {
                case "true", "yes", "on", "y": return .bool(true)
                case "false", "no", "off", "n": return .bool(false)
                default: throw mustBe("a boolean")
                }
            case "tag:yaml.org,2002:int", "tag:yaml.org,2002:float":
                if case .value(.number(let digits)) = plain(text) { return .number(digits) }
                throw mustBe("a number")
            case "tag:yaml.org,2002:binary", "tag:yaml.org,2002:timestamp": return .string(text)
            default: break
            }
            noteTag(scalar.tag)
            guard scalar.style == .plain || scalar.style == .any else { return .string(text) }
            switch plain(text) {
            case .value(let value): return value
            case .text: return .string(text)
            case .ambiguous:
                if keptAsText.count < 3, !keptAsText.contains(text) { keptAsText.append(String(text.prefix(20))) }
                return .string(text)
            }
        }

        private mutating func noteTag(_ tag: Tag) {
            let name = tag.description
            if droppedTag == nil, name.hasPrefix("!"), name != "!" { droppedTag = String(name.prefix(24)) }
        }

        private mutating func spend(_ amount: Int) throws {
            budget -= amount
            if budget < 0 { throw Failure(message: "the aliases in this YAML expand to more than 10 MB, so it was stopped") }
        }
    }

    /// Yams compares the keys of each object before this code gets them. If aliases make a key, the comparison can
    /// take almost infinite time. Thus this code refuses that mixture. A small number of aliases is safe.
    static func couldHashForever(_ text: String) -> Bool {
        var aliases = 0
        var hasComplexKey = false
        var atStart = true
        var previous: UInt8 = 0x0A
        let bytes = Array(text.utf8)
        func isSpace(_ byte: UInt8) -> Bool { byte == 0x20 || byte == 0x09 || byte == 0x0A || byte == 0x0D }
        func colonFollows(_ start: Int) -> Bool {
            var index = start
            while index < bytes.count, bytes[index] == 0x20 || bytes[index] == 0x09 { index += 1 }
            return index < bytes.count && bytes[index] == 0x3A
        }
        for (index, byte) in bytes.enumerated() {
            let opensToken = isSpace(previous) || previous == 0x5B || previous == 0x7B || previous == 0x2C
            switch byte {
            case 0x2A where opensToken: // *
                var end = index + 1
                while end < bytes.count, !isSpace(bytes[end]), !"[]{},:".utf8.contains(bytes[end]) { end += 1 }
                if end > index + 1 {
                    aliases += 1
                    if colonFollows(end) { hasComplexKey = true }
                }
            case 0x3F where atStart && (index + 1 == bytes.count || isSpace(bytes[index + 1])): hasComplexKey = true // ?
            case 0x5D, 0x7D: if colonFollows(index + 1) { hasComplexKey = true } // ] and }
            default: break
            }
            if byte == 0x0A || "[{,-?".utf8.contains(byte) { atStart = true } else if !isSpace(byte) { atStart = false }
            previous = byte
        }
        return hasComplexKey && aliases > 16
    }

    // MARK: Errors

    static func explain(_ error: YamlError, in text: String) -> TextToolResult {
        switch error {
        case .scanner(let context, let problem, let mark, _), .parser(let context, let problem, let mark, _), .composer(let context, let problem, let mark, _):
            let (message, line) = hint(problem, context: context?.text ?? "", line: mark.line, contextLine: context?.mark.line, text: text)
            return .failure("Line \(line)\(line == mark.line ? ", column \(mark.column)" : ""): \(message).", line: line)
        case .reader(_, let offset, _, _):
            let line = offset.map { 1 + text.prefix($0).filter(\.isNewline).count }
            return .failure((line.map { "Line \($0): there" } ?? "There") + " is an invisible control character that YAML does not allow. Remove it.", line: line)
        case .duplicatedKeysInMapping(let keys, let context):
            let name = JSONFormat.quoted(keys.first ?? "")
            return .failure("Line \(context.mark.line): the key \(name) is used twice in the same object. Rename or remove one.", line: context.mark.line)
        default:
            return .failure("This YAML could not be read.")
        }
    }

    private static func hint(_ problem: String, context: String, line: Int, contextLine: Int?, text: String) -> (String, Int) {
        let source = text.split(maxSplits: line, omittingEmptySubsequences: false) { $0 == "\n" || $0 == "\r\n" }
        let content = line <= source.count && line > 0 ? source[line - 1] : ""
        if content.prefix(while: { $0 == " " || $0 == "\t" }).contains("\t") {
            return ("use spaces instead of tabs to indent", line)
        }
        if problem.contains("escape") || problem.contains("hexdecimal") { return ("write \\\\ for a backslash, or use single quotes", line) }
        if context.contains("quoted scalar"), let contextLine { return ("this quote is never closed", contextLine) }
        if context.contains("flow sequence"), let contextLine { return ("this [ is missing its ], or a comma is missing inside it", contextLine) }
        if context.contains("flow mapping"), let contextLine { return ("this { is missing its }, or a comma is missing inside it", contextLine) }
        if problem.contains("mapping values are not allowed") {
            return ("check the indentation here, or put the text in quotes if it contains a colon", line)
        }
        if problem.contains("could not find expected ':'") { return ("add a colon and a space after the key", contextLine ?? line) }
        if problem.contains("undefined alias") { return ("this alias has no matching & anchor before it", line) }
        if problem.contains("did not find expected key") || problem.contains("did not find expected '-'") || problem.contains("<document start>") {
            return ("this line does not fit the ones above. Check its indentation", line)
        }
        if problem.contains("cannot start any token") { return ("put the text in quotes. It starts with a character that YAML reserves", line) }
        if problem.lowercased().contains("nesting") || problem.contains("exceeded maximum depth") { return ("this is nested too deeply", line) }
        return (problem, line)
    }
}
