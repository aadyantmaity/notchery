import Core
import Foundation

/// Does the layout of SQL. It changes only the space between tokens and, as an option, the case of keywords.
///
/// It reads the result again and compares it with the input. If one token is different, it returns the input without
/// changes.
enum SQLFormat {
    enum Keywords: Hashable, Sendable { case upper, keep }

    static func result(_ text: String, keywords: Keywords) -> TextToolResult {
        let bytes = Array(text.utf8)
        let lexed = SQLLexer.tokens(of: bytes)
        guard !lexed.tokens.isEmpty else { return .failure("There is nothing here yet. Type or paste SQL.") }
        if let unclosed = lexed.unclosed {
            let (line, column) = JSONFormat.location(of: unclosed, in: bytes)
            let problem = switch bytes[unclosed] {
            case UInt8(ascii: "/"): "this comment is never closed. Add */"
            case UInt8(ascii: "$"): "this $ quote is never closed"
            default: "this quote is never closed"
            }
            return .failure("Line \(line), column \(column): \(problem).", line: line)
        }
        guard let output = format(bytes, lexed: lexed, keywords: keywords) else {
            return .success(text, note: "Left as it was, because it could not be laid out safely")
        }
        let statements = statementCount(lexed.tokens, bytes)
        var note = counted(statements, "statement")
        if let position = lexed.ambiguousFrom {
            let line = JSONFormat.location(of: position, in: bytes).0
            note += ". Left as it was from line \(line), because databases disagree about the quotes there"
        }
        return .success(output, note: note)
    }

    /// The text after the layout, also for incorrect input. A string or comment without an end continues to the end
    /// without changes.
    static func format(_ text: String, keywords: Keywords) -> String { layOut(text, keywords: keywords) ?? text }

    /// Nil if the result does not have the same tokens.
    static func layOut(_ text: String, keywords: Keywords) -> String? {
        let bytes = Array(text.utf8)
        return format(bytes, lexed: SQLLexer.tokens(of: bytes), keywords: keywords)
    }

    private static func format(_ bytes: [UInt8], lexed: SQLLexer.Output, keywords: Keywords) -> String? {
        var layout = SQLLayout(bytes: bytes, tokens: lexed.tokens, keywords: keywords)
        let output = layout.run()
        guard isSame(bytes, lexed.tokens, output, SQLLexer.tokens(of: output).tokens) else { return nil }
        return String(decoding: output, as: UTF8.self)
    }

    /// Tells if two texts have the same tokens. Only plain words can be different, and only in their case.
    static func isSame(_ a: [UInt8], _ aTokens: [SQLToken], _ b: [UInt8], _ bTokens: [SQLToken]) -> Bool {
        guard aTokens.count == bTokens.count else { return false }
        return zip(aTokens, bTokens).allSatisfy { first, second in
            guard first.kind == second.kind, first.range.count == second.range.count else { return false }
            if a[first.range].elementsEqual(b[second.range]) { return true }
            return first.kind == .word && SQLLexer.lowercased(a[first.range]) == SQLLexer.lowercased(b[second.range])
        }
    }

    private static func statementCount(_ tokens: [SQLToken], _ bytes: [UInt8]) -> Int {
        var count = 0
        var hasContent = false
        for token in tokens where token.kind != .lineComment && token.kind != .blockComment {
            if token.kind == .symbol, bytes[token.range.lowerBound] == UInt8(ascii: ";") {
                if hasContent { count += 1 }
                hasContent = false
            } else {
                hasContent = true
            }
        }
        return count + (hasContent ? 1 : 0)
    }

    /// Words that are never usual names in the common databases. Other words, such as date, name and user, keep
    /// their case.
    static let keywords: Set<String> = [
        "select", "from", "where", "group", "by", "having", "order", "limit", "offset", "fetch", "union", "all", "intersect",
        "except", "distinct", "as", "on", "using", "join", "left", "right", "full", "inner", "outer", "cross", "natural",
        "lateral", "and", "or", "not", "in", "is", "null", "like", "ilike", "between", "exists", "case", "when", "then",
        "else", "end", "insert", "into", "values", "update", "set", "delete", "returning", "with", "recursive", "create",
        "table", "view", "index", "unique", "primary", "foreign", "key", "references", "constraint", "check", "default",
        "alter", "drop", "truncate", "cascade", "restrict", "if", "asc", "desc", "nulls", "over", "partition", "window",
        "true", "false", "add", "column", "grant", "revoke", "to", "begin", "commit", "rollback", "conflict", "do",
        "nothing", "merge", "matched", "qualify", "temporary", "materialized", "replace", "function", "returns",
        "trigger", "before", "after", "for", "each", "row", "execute", "procedure", "cast", "collate", "explain", "analyze",
    ]
}

private struct SQLLayout {
    private struct Frame {
        enum Kind { case statement, subquery, columns, inline }
        var kind: Kind
        var indent: Int
        /// The current clause, such as "select".
        var clause = ""
        /// Clause keywords start new lines only in queries, not in GRANT or CREATE TRIGGER.
        var isQuery = false
        var firstWord = ""
        var awaitsBetween = false
        var caseIndents: [Int?] = []
    }

    private enum Gap { case none, space, line(Int) }

    let bytes: [UInt8]
    let tokens: [SQLToken]
    let keywords: SQLFormat.Keywords
    /// Lowercase words, or the symbol. Empty for strings, comments and names.
    private let words: [String]
    /// For each SELECT or SET, this tells if its list has more than one item. For each CASE, it tells if there is
    /// more than one WHEN.
    private let isLong: [Bool]
    private var output: [UInt8] = []
    private var frames = [Frame(kind: .statement, indent: 0)]
    /// The indent of a line break that the last token requested.
    private var requestedLine: Int?
    /// The statement already contains a bracket.
    private var hasBracket = false

    init(bytes: [UInt8], tokens: [SQLToken], keywords: SQLFormat.Keywords) {
        self.bytes = bytes
        self.tokens = tokens
        self.keywords = keywords
        let all = tokens.map { token in
            token.kind == .word || token.kind == .symbol ? SQLLexer.lowercased(bytes[token.range]) : ""
        }
        words = all.indices.map { Self.isPlaceholder($0, in: all, tokens) ? "" : all[$0] }
        isLong = Self.longLists(words)
    }

    /// The name in `:limit`, `@from`, `{limit}` or `%(limit)s` is not a keyword.
    private static func isPlaceholder(_ index: Int, in words: [String], _ tokens: [SQLToken]) -> Bool {
        guard index > 0, tokens[index].kind == .word, !tokens[index].spaceBefore else { return false }
        let previous = words[index - 1]
        if previous.hasSuffix(":") || previous.hasSuffix("@") { return true }
        guard index + 1 < tokens.count, !tokens[index + 1].spaceBefore else { return false }
        if previous.hasSuffix("{") { return words[index + 1] == "}" }
        return previous == "(" && index > 1 && words[index - 2].hasSuffix("%") && !tokens[index - 1].spaceBefore && words[index + 1] == ")"
    }

    private static func longLists(_ words: [String]) -> [Bool] {
        var isLong = [Bool](repeating: false, count: words.count)
        var lists: [Int?] = [nil]
        var cases: [(index: Int, whens: Int)] = []
        for (index, word) in words.enumerated() {
            switch word {
            case "select", "set": lists[lists.count - 1] = index
            case "from", "where", "returning": lists[lists.count - 1] = nil
            case "(": lists.append(nil)
            case ")": if lists.count > 1 { lists.removeLast() }
            case ";": lists = [nil]; cases = []
            case ",": if let list = lists[lists.count - 1] { isLong[list] = true }
            case "case": cases.append((index, 0))
            case "when":
                if !cases.isEmpty {
                    cases[cases.count - 1].whens += 1
                    if cases[cases.count - 1].whens > 1 { isLong[cases[cases.count - 1].index] = true }
                }
            case "end": _ = cases.popLast()
            default: break
            }
        }
        return isLong
    }

    private func word(_ index: Int) -> String { words.indices.contains(index) ? words[index] : "" }
    private var top: Frame {
        get { frames[frames.count - 1] }
        set { frames[frames.count - 1] = newValue }
    }

    mutating func run() -> [UInt8] {
        output.reserveCapacity(bytes.count + bytes.count / 4)
        /// A line break that the last token requested. It is for the next token that is not a comment at the end of
        /// a line.
        var pending: Int?
        for index in tokens.indices {
            let token = tokens[index]
            let isComment = token.kind == .lineComment || token.kind == .blockComment
            var gap: Gap
            if isComment {
                let isAlone = token.newlineBefore && index > 0
                gap = isAlone ? .line(pending ?? top.indent) : spacing(index)
            } else {
                var next: Int?
                requestedLine = pending
                let wanted = arrange(index, next: &next)
                gap = wanted.map(Gap.line) ?? pending.map(Gap.line) ?? spacing(index)
                pending = next
            }
            // These use all of their line. Thus the next token must be on a new line.
            if index > 0, case .line = gap {} else if index > 0, endsLine(index - 1) { gap = .line(top.indent) }
            if token.kind == .verbatim, token.newlineBefore { gap = .line(0) }
            if isAloneOnLine(index) { gap = .line(0) }
            emit(index, after: gap)
            if word(index) == ";", frames.count == 1 || top.kind != .inline {
                frames = [Frame(kind: .statement, indent: 0)]
                pending = 0
                hasBracket = false
                statementStart = index + 1
            }
        }
        return output
    }

    /// GO in SQL Server and / in Oracle have a function only on their own line.
    private func isAloneOnLine(_ index: Int) -> Bool {
        guard word(index) == "go" || word(index) == "/" else { return false }
        return (index == 0 || tokens[index].newlineBefore) && (index + 1 == tokens.count || tokens[index + 1].newlineBefore)
    }

    private func endsLine(_ index: Int) -> Bool {
        let token = tokens[index]
        return token.kind == .lineComment || token.kind == .verbatim && tokens.indices.contains(index + 1) && tokens[index + 1].newlineBefore
            || isAloneOnLine(index)
    }

    private mutating func emit(_ index: Int, after gap: Gap) {
        let token = tokens[index]
        if !output.isEmpty {
            switch gap {
            case .none: break
            case .space: output.append(0x20)
            case .line(let indent):
                let isNewStatement = word(index - 1) == ";" && token.kind != .verbatim
                if output.last != 0x0A { output.append(0x0A) }
                if isNewStatement { output.append(0x0A) }
                output.append(contentsOf: repeatElement(0x20, count: min(indent, 40) * 2))
            }
        }
        if token.kind == .word, keywords == .upper, isKeyword(index) {
            output.append(contentsOf: bytes[token.range].map { (0x61...0x7A).contains($0) ? $0 & 0xDF : $0 })
        } else {
            output.append(contentsOf: bytes[token.range])
        }
    }

    private func isKeyword(_ index: Int) -> Bool {
        SQLFormat.keywords.contains(words[index]) && word(index - 1) != "." && word(index + 1) != "."
            && !word(index - 1).hasSuffix("@") && !word(index - 1).hasSuffix(":")
    }

    // MARK: Lines

    private static let joinWords: Set<String> = ["join", "left", "right", "full", "inner", "outer", "cross", "natural", "lateral"]

    /// Updates the frames for one token. Returns the indent if the token starts a line. Sets `next` if the next
    /// token must start a line.
    private mutating func arrange(_ index: Int, next: inout Int?) -> Int? {
        let word = words[index]
        let previous = self.word(index - 1)
        let following = self.word(index + 1)
        let indent = top.indent
        guard !word.isEmpty, previous != "." else { return nil }
        if top.firstWord.isEmpty, tokens[index].kind == .word {
            top.firstWord = word
            top.isQuery = ["select", "with", "insert", "update", "delete", "merge", "replace", "values", "explain"].contains(word)
        }

        switch word {
        case "(":
            if following == "select" || following == "with" {
                frames.append(Frame(kind: .subquery, indent: lineIndent() + 1))
                next = top.indent
            } else if top.kind == .statement, top.firstWord == "create", !hasBracket, opensColumns(index) {
                frames.append(Frame(kind: .columns, indent: indent + 1))
                next = top.indent
            } else {
                frames.append(Frame(kind: .inline, indent: indent))
            }
            hasBracket = true
            return nil
        case ")":
            guard frames.count > 1 else { return nil }
            let closed = frames.removeLast()
            return closed.kind == .inline ? nil : closed.indent - 1
        case ",":
            switch top.kind {
            case .inline: break
            case .columns: next = indent
            default:
                if !top.caseIndents.isEmpty { break }
                if top.clause == "select" || top.clause == "set" || top.clause == "values" { next = indent + 1 }
                if top.clause == "with" { next = indent }
            }
            return nil
        default: break
        }
        guard top.kind != .inline, top.kind != .columns, tokens[index].kind == .word else { return nil }

        switch word {
        case "case":
            top.caseIndents.append(isLong[index] ? (requestedLine ?? lineIndent()) + 1 : nil)
            return nil
        case "when", "else":
            return top.caseIndents.last ?? nil
        case "end":
            return top.caseIndents.popLast().flatMap { $0 }.map { $0 - 1 }
        default: break
        }
        guard top.caseIndents.isEmpty else { return nil }

        // Not in GRANT SELECT, or CREATE POLICY … FOR SELECT.
        if word == "select" && previous != "for" && !["grant", "revoke", "alter", "comment"].contains(top.firstWord) || word == "with" && previous == "as" {
            top.isQuery = true
        }
        guard top.isQuery else { return nil }

        switch word {
        case "select":
            top.clause = "select"
            if isLong[index], !["distinct", "all", "top"].contains(following) { next = indent + 1 }
            return indent
        case "distinct" where previous == "select", "all" where previous == "select":
            if isLong[index - 1], following != "on" { next = indent + 1 }
            return nil
        case "with":
            guard isFirst(index) || previous == "(" || previous == "as" else { return nil }
            top.clause = "with"
            return indent
        case "from":
            if previous == "delete" || previous == "distinct" && ["is", "not"].contains(self.word(index - 2)) { return nil }
            top.clause = "from"
            return indent
        case "where", "having", "qualify", "window", "returning", "limit", "fetch", "union", "intersect", "except":
            guard previous != "fetch" else { return nil }
            top.clause = word
            return indent
        case "offset" where previous != "limit":
            return indent
        case "group" where following == "by", "order" where following == "by":
            guard previous != "within" else { return nil }
            top.clause = word
            return indent
        case "values":
            guard top.clause != "values", ["insert", "replace", "with", "values"].contains(top.firstWord), top.clause != "set" else { return nil }
            top.clause = "values"
            return indent
        case "set":
            guard previous != "update", ["update", "insert", "merge", "with"].contains(top.firstWord) else { return nil }
            top.clause = "set"
            if isLong[index] { next = indent + 1 }
            return indent
        case "on" where following == "conflict" || following == "duplicate":
            top.clause = "conflict"
            return indent
        case "between":
            top.awaitsBetween = true
            return nil
        case "and" where top.awaitsBetween:
            top.awaitsBetween = false
            return nil
        case "and", "or":
            return indent + 1
        case _ where Self.joinWords.contains(word):
            // left(name, 3) is a function.
            if Self.joinWords.contains(previous) || following == "(" && word != "join" && word != "lateral" { return nil }
            if word == "lateral" { return nil }
            top.clause = "join"
            return indent
        default:
            return nil
        }
    }

    /// The indent of the current line.
    private func lineIndent() -> Int {
        var start = output.count
        while start > 0, output[start - 1] != 0x0A { start -= 1 }
        return output[start...].prefix { $0 == 0x20 }.count / 2
    }

    private var statementStart = 0
    /// Tells if a token is the first of its statement. This ignores comments.
    private func isFirst(_ index: Int) -> Bool {
        tokens[min(statementStart, index)..<index].allSatisfy { $0.kind == .lineComment || $0.kind == .blockComment }
    }

    /// The list of columns in CREATE TABLE.
    private func opensColumns(_ index: Int) -> Bool {
        let head = words[min(statementStart, index)..<index]
        return head.contains("table") && !head.contains("(") && !head.contains("as")
    }

    // MARK: Spaces

    private static let spacedOperators: Set<String> = ["=", "<=", ">=", "<>", "!=", "||"]
    private static let wordsBeforeBracket: Set<String> = [
        "in", "values", "as", "on", "and", "or", "not", "exists", "where", "from", "select", "over", "using", "by", "when",
        "then", "else", "join", "having", "union", "all", "except", "intersect", "with", "into",
    ]

    private func spacing(_ index: Int) -> Gap {
        guard index > 0 else { return .none }
        let token = tokens[index]
        let word = words[index]
        let previous = words[index - 1]
        let before = tokens[index - 1]
        let asWritten: Gap = token.spaceBefore ? .space : .none
        // Postgres joins two strings only if there is a line break between them.
        if token.kind == .string, before.kind == .string, token.newlineBefore { return .line(top.indent + 1) }
        if token.kind == .verbatim || before.kind == .verbatim { return token.newlineBefore ? .line(0) : asWritten }
        if token.kind == .lineComment || token.kind == .blockComment || before.kind == .blockComment { return asWritten }
        if word == "," || word == ";" || word == ")" || previous == "(" { return .none }
        if word == "." || previous == "." { return asWritten }
        if word == "(" {
            let isKeyword = before.kind == .word && Self.wordsBeforeBracket.contains(previous) && self.word(index - 2) != "."
            return isKeyword ? .space : asWritten
        }
        if previous == "," || Self.spacedOperators.contains(word) || Self.spacedOperators.contains(previous) { return .space }
        return asWritten
    }
}

// MARK: Detecting

enum SQLLook {
    /// SELECT, FROM and WITH are also English words. Thus this examines the structure of the statement and not only
    /// its words.
    static func score(_ bytes: [UInt8], isCut: Bool) -> Double {
        let lexed = SQLLexer.tokens(of: bytes)
        var tokens = lexed.tokens.filter { $0.kind != .lineComment && $0.kind != .blockComment }
        tokens = Array(tokens.drop { bytes[$0.range.lowerBound] == UInt8(ascii: "(") })
        guard tokens.count > 1, tokens[0].kind == .word else { return 0 }
        let words = tokens.map { token -> String in
            switch token.kind {
            case .word, .symbol: SQLLexer.lowercased(bytes[token.range])
            case .number: "0"
            case .string: "''"
            default: "\"\""
            }
        }
        let first = String(decoding: bytes[tokens[0].range], as: UTF8.self)
        guard var start = starts(words) else { return 0 }
        guard !isCut || start > 0 || words.count > 2 else { return 0 }
        start = max(start, 1)

        // Signs that this text is code and not a sentence.
        let end = words.firstIndex(of: ";") ?? words.count
        let statement = Array(words[..<end])
        guard !readsLikeEnglish(statement) else { return 0 }
        var points = 0
        if end < words.count { points += 2 }
        if first == first.uppercased() { points += 1 }
        let signs: Set<String> = ["*", "=", "<", ">", "<=", ">=", "<>", "!=", "||", "::", "0", "''", "\"\"", "."]
        points += min(statement.filter { signs.contains($0) }.count, 2)
        let pairs = zip(statement, statement.dropFirst())
        if pairs.contains(where: { ["group", "order", "partition"].contains($0.0) && $0.1 == "by" }) { points += 1 }
        if pairs.contains(where: { $0.1 == "(" && $0.0.first?.isLetter == true }) { points += 1 }
        if statement.contains("join"), statement.contains("on") || statement.contains("using") { points += 1 }

        // "select name from users" has no other sign of SQL, but a sentence starts with a capital letter.
        let isCapitalized = first.first?.isUppercase == true && first != first.uppercased()
        // "create user accounts" and "drop index page" are usually notes.
        if statement.count == 3, points == 0 || isCapitalized, ["create", "drop"].contains(words[0]),
           !["table", "view", "database"].contains(words[1]) { return 0 }
        if points == 0 { return isCapitalized ? 0 : 0.6 }
        if points == 1 && isCapitalized { return 0.3 }
        return points == 1 ? 0.85 : 0.95
    }

    /// Tells if the first words are the start of a statement. Returns the number of words that it examined.
    private static func starts(_ words: [String]) -> Int? {
        func at(_ index: Int) -> String { index < words.count ? words[index] : "" }
        func isName(_ index: Int) -> Bool {
            let word = at(index)
            return word == "\"\"" || word.first.map { $0.isLetter || $0 == "_" || $0 == "#" || $0 == "@" || $0 == "{" } == true
        }
        /// Ignores `schema.table`.
        func afterName(_ index: Int) -> Int? {
            guard isName(index) else { return nil }
            var index = index + 1
            while at(index) == ".", isName(index + 1) { index += 2 }
            return index
        }
        func skip(_ options: Set<String>, from index: Int) -> Int {
            var index = index
            while options.contains(at(index)) { index += 1 }
            return index
        }
        func isEnd(_ index: Int) -> Bool { index >= words.count || at(index) == ";" }
        let objects: Set<String> = ["table", "view", "index", "function", "procedure", "trigger", "schema", "database", "type", "sequence", "extension", "role", "user", "policy"]

        guard let verb = words.first else { return nil }
        switch verb {
        case "select":
            if let from = words.firstIndex(of: "from"), from > 1 { return isName(from + 1) || at(from + 1) == "(" || at(from + 1) == "''" ? from : nil }
            // SELECT 1, SELECT now(), SELECT 'a' AS b
            let isExpression = ["0", "''", "@", "@@", "*"].contains(at(1)) || at(1).hasPrefix("@") || isName(1) && at(2) == "("
            return isExpression && words.count < 60 ? 1 : nil
        case "with":
            let name = skip(["recursive"], from: 1)
            guard var next = afterName(name) else { return nil }
            if at(next) == "(" {
                guard let close = words[next...].firstIndex(of: ")") else { return nil }
                next = close + 1
            }
            guard at(next) == "as" else { return nil }
            next = skip(["not", "materialized"], from: next + 1)
            return at(next) == "(" && ["select", "insert", "update", "delete", "values", "with", "(", ""].contains(at(next + 1)) ? next : nil
        case "insert", "replace":
            let into = skip(["ignore", "or", "replace", "overwrite"], from: 1)
            guard at(into) == "into" || at(into) == "table" && at(into - 1) == "overwrite", let next = afterName(skip(["table"], from: into + 1)) else { return nil }
            return ["(", "values", "select", "default", "set", "with"].contains(at(next)) ? next : nil
        case "update":
            guard let next = afterName(skip(["only"], from: 1)) else { return nil }
            guard let set = (next...(next + 2)).first(where: { at($0) == "set" }), let target = afterName(set + 1) else { return nil }
            return at(target) == "=" || at(set + 1) == "(" ? target : nil
        case "delete":
            guard at(1) == "from", let next = afterName(skip(["only"], from: 2)) else { return nil }
            return isEnd(next) || ["where", "using", "as", "returning"].contains(at(next)) || at(next + 1) == "where" ? next : nil
        case "merge":
            guard at(1) == "into", let next = afterName(2) else { return nil }
            return words[next...].prefix(6).contains("using") ? next : nil
        case "create", "drop":
            let object = skip(["or", "replace", "temp", "temporary", "unique", "materialized", "unlogged", "global", "local", "external", "virtual", "clustered", "nonclustered"], from: 1)
            guard objects.contains(at(object)) else { return nil }
            let name = skip(["concurrently", "if", "not", "exists"], from: object + 1)
            let isGuarded = at(name - 1) == "exists"
            guard let next = afterName(name) else { return nil }
            if words[0] == "drop" { return isEnd(next) || ["cascade", "restrict", ",", "on"].contains(at(next)) ? next : nil }
            switch at(object) {
            case "table": return ["(", "as", "like", "using"].contains(at(next)) ? next : nil
            case "view": return at(next) == "as" || at(next) == "(" ? next : nil
            case "index": return at(next) == "on" && words[next...].contains("(") ? next : nil
            case "function", "procedure": return at(next) == "(" ? next : nil
            case "trigger": return ["before", "after", "instead", "on"].contains(at(next)) ? next : nil
            case "type": return at(next) == "as" ? next : nil
            default: return isGuarded || isEnd(next) ? next : nil
            }
        case "alter":
            guard objects.contains(at(1)), let next = afterName(skip(["if", "exists", "only"], from: 2)) else { return nil }
            return ["add", "drop", "alter", "rename", "set", "modify", "change", "owner", "enable", "disable", "attach", "detach"].contains(at(next)) ? next : nil
        case "truncate":
            guard at(1) == "table", let next = afterName(2) else { return nil }
            return isEnd(next) || ["cascade", "restart", ","].contains(at(next)) ? next : nil
        case "explain":
            return starts(Array(words.drop { ["explain", "analyze", "verbose"].contains($0) })).map { $0 + 1 }
        default:
            return nil
        }
    }

    /// SQL does not contain articles, or three names in sequence.
    private static func readsLikeEnglish(_ words: [String]) -> Bool {
        let articles: Set<String> = ["the", "a", "an", "your", "my", "our", "their", "this", "these", "some"]
        let isDefinition = words[0] == "create" || words[0] == "alter"
        var run = 0
        for (index, word) in words.enumerated() {
            guard word.first?.isLetter == true else { run = 0; continue }
            let next = index + 1 < words.count ? words[index + 1] : ""
            if articles.contains(word), next.first?.isLetter == true, !SQLFormat.keywords.contains(next) { return true }
            run = SQLFormat.keywords.contains(word) ? 0 : run + 1
            if run >= 3, !isDefinition { return true }
        }
        return false
    }
}
