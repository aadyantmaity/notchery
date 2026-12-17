import Foundation

/// Calculates typed arithmetic and answers questions about percentages.
///
/// No function here calls itself. Thus deep nesting cannot use all of the stack.
enum Calculator {
    struct Answer: Equatable, Sendable {
        let value: Number
        /// The answer to "what percent", with a percent sign.
        var isPercentage = false
        /// This read "80 + 15%" as 15% of 80, and not as 0.15.
        var tookPercentOfLeft = false

        func text(grouped: Bool) -> String { value.text(grouped: grouped) + (isPercentage ? "%" : "") }
    }

    static let maximumLength = 10_000

    static func answer(_ text: String) throws(InputProblem) -> Answer {
        guard text.utf8.count <= maximumLength else { throw InputProblem("That is too long. Use fewer than \(maximumLength) characters.") }
        return try answer(tokens(text), end: text.count)
    }

    // MARK: Tokens

    enum Operator: Sendable { case plus, minus, times, divide, power, of, off }

    struct Token: Equatable, Sendable {
        enum Kind: Equatable, Sendable { case number(Number), symbol(Operator), open, close, percent, root, equals, word(String) }
        let kind: Kind
        let range: Range<Int>
        /// The text from the user, for messages.
        let text: String
    }

    static func tokens(_ text: String) throws(InputProblem) -> [Token] {
        let characters = Array(text)
        var tokens: [Token] = []
        var index = 0
        var currency: Character?

        func next(after place: Int) -> Character? { characters[min(place + 1, characters.count)...].first { !$0.isWhitespace } }
        func add(_ kind: Token.Kind, _ length: Int = 1) {
            tokens.append(Token(kind: kind, range: index..<index + length, text: String(characters[index..<index + length])))
            index += length
        }

        while index < characters.count {
            let character = characters[index]
            if character.isWhitespace { index += 1; continue }
            if Number.isDigit(character) || character == "." {
                let start = index
                let number = try Number.scan(characters, at: &index)
                if characters[start..<index] == ["0"], index + 1 < characters.count, "xXbBoO".contains(characters[index]), characters[index + 1].isHexDigit {
                    while index < characters.count, characters[index].isLetter || characters[index].isNumber { index += 1 }
                    throw InputProblem("Only ordinary decimal numbers work here.", at: start..<index)
                }
                tokens.append(Token(kind: .number(number), range: start..<index, text: String(characters[start..<index])))
                continue
            }
            switch character {
            case "+", "＋": add(.symbol(.plus))
            case "-", "−", "–": add(.symbol(.minus))
            case "*" where index + 1 < characters.count && characters[index + 1] == "*": add(.symbol(.power), 2)
            case "*", "×", "·", "∙", "⋅": add(.symbol(.times))
            case "/", "÷", "∕": add(.symbol(.divide))
            case "^": add(.symbol(.power))
            case "(", "[": add(.open)
            case ")", "]": add(.close)
            case "%": add(.percent)
            case "√": add(.root)
            case "=": add(.equals)
            case "?" where next(after: index) == nil: index += 1
            case _ where character.unicodeScalars.first?.properties.generalCategory == .currencySymbol:
                guard currency == nil || currency == character else {
                    throw InputProblem("These are different currencies, and this does not know the exchange rate.", at: index..<index + 1)
                }
                currency = character
                index += 1
            case _ where character.isLetter:
                var end = index
                while end < characters.count, characters[end].isLetter || "'’".contains(characters[end]) { end += 1 }
                // In "3x4" and "3 x 4", only the x is the sign.
                let word = String(characters[index..<end]).lowercased().replacing("’", with: "'")
                let follower = next(after: end - 1)
                switch word {
                case "x" where follower.map { Number.isDigit($0) || ".(√".contains($0) } ?? tokens.last.map(endsValue) ?? false:
                    add(.symbol(.times))
                case "plus": add(.symbol(.plus), end - index)
                case "minus": add(.symbol(.minus), end - index)
                case "times": add(.symbol(.times), end - index)
                case "of": add(.symbol(.of), end - index)
                case "off": add(.symbol(.off), end - index)
                case "percent", "percentage", "pct": add(.percent, end - index)
                case "sqrt": add(.root, end - index)
                case "pi", "π": add(.number(pi), end - index)
                default: add(.word(word), end - index)
                }
            default:
                throw InputProblem("“\(character)” does not belong in a calculation.", at: index..<index + 1)
            }
        }
        return tokens
    }

    private static let pi: Number = {
        // One third of three times pi. Thus it is a rounded value.
        let almost = Number(literal: "3.1415926535897932384626433832795028842")
        return (try? almost + Number(literal: "1e-60")) ?? almost
    }()

    private static func endsValue(_ token: Token) -> Bool {
        switch token.kind {
        case .number, .close, .percent: true
        default: false
        }
    }

    // MARK: Questions

    private static func answer(_ all: [Token], end: Int) throws(InputProblem) -> Answer {
        var tokens = all[...]
        if tokens.last?.kind == .equals { tokens.removeLast() }
        if let sign = tokens.first(where: { $0.kind == .equals }) {
            throw InputProblem("“=” can only be at the end.", at: sign.range)
        }
        for opening in [["calculate"], ["what", "is", "the"], ["what", "is"], ["what's", "the"], ["what's"], ["whats"]] where starts(tokens, opening) {
            tokens = tokens.dropFirst(opening.count)
            break
        }
        guard !tokens.isEmpty else { throw InputProblem("Type a calculation, such as 12 * (3 + 4) or 15% of 80.", isUnfinished: true) }

        func value(_ part: ArraySlice<Token>) throws(InputProblem) -> Value {
            try evaluate(part, end: tokens[part.endIndex...].first?.range.lowerBound ?? end)
        }
        func share(_ part: ArraySlice<Token>, of whole: ArraySlice<Token>) throws(InputProblem) -> Answer {
            let part = try value(part), whole = try value(whole)
            guard !whole.number.isZero else { throw InputProblem("Nothing can be a percentage of zero.", at: whole.range) }
            return Answer(value: try blaming(whole.range) { () throws(InputProblem) in try part.number * Number(100) / whole.number }, isPercentage: true)
        }
        func whole(_ part: ArraySlice<Token>, share: ArraySlice<Token>) throws(InputProblem) -> Answer {
            let part = try value(part), share = try value(share)
            guard share.isPercent else { throw InputProblem("This should be a percentage, such as 15%.", at: share.range) }
            return Answer(value: try blaming(share.range) { () throws(InputProblem) in try part.number / share.number })
        }

        // 12 is what percent of 80. What percent of 80 is 12. What percent is 12 of 80. 12 as a percentage of 80.
        for phrase in [["is", "what", "%", "of"], ["as", "a", "%", "of"], ["as", "%", "of"]] {
            if let found = find(phrase, in: tokens) { return try share(tokens[..<found.lowerBound], of: tokens[found.upperBound...]) }
        }
        if starts(tokens, ["what", "%", "of"]), let found = find(["is"], in: tokens) {
            return try share(tokens[found.upperBound...], of: tokens[(tokens.startIndex + 3)..<found.lowerBound])
        }
        if starts(tokens, ["what", "%", "is"]), let found = find(["of"], in: tokens) {
            return try share(tokens[(tokens.startIndex + 3)..<found.lowerBound], of: tokens[found.upperBound...])
        }
        // 15% of what is 12. 12 is 15% of what.
        if let found = find(["of", "what", "is"], in: tokens) {
            return try whole(tokens[found.upperBound...], share: tokens[..<found.lowerBound])
        }
        if let found = find(["of", "what"], in: tokens), found.upperBound == tokens.endIndex, let middle = find(["is"], in: tokens) {
            return try whole(tokens[..<middle.lowerBound], share: tokens[middle.upperBound..<found.lowerBound])
        }
        // Percent change from 80 to 100.
        if starts(tokens, ["%", "change", "from"]), let found = find(["to"], in: tokens) {
            let old = try value(tokens[(tokens.startIndex + 3)..<found.lowerBound]), new = try value(tokens[found.upperBound...])
            guard !old.number.isZero else { throw InputProblem("A change from zero has no percentage.", at: old.range) }
            let change = try blaming(old.range) { () throws(InputProblem) in try (new.number - old.number) * Number(100) / old.number.magnitude }
            return Answer(value: change, isPercentage: true)
        }

        var tookPercentOfLeft = false
        let result = try evaluate(tokens, end: end, tookPercentOfLeft: &tookPercentOfLeft)
        return Answer(value: result.number, tookPercentOfLeft: tookPercentOfLeft)
    }

    private static func matches(_ token: Token, _ word: String) -> Bool {
        switch token.kind {
        case .word(let text): text == word
        case .percent: word == "%"
        case .symbol(.of): word == "of"
        default: false
        }
    }

    private static func starts(_ tokens: ArraySlice<Token>, _ words: [String]) -> Bool {
        tokens.count >= words.count && zip(tokens, words).allSatisfy(matches)
    }

    private static func find(_ words: [String], in tokens: ArraySlice<Token>) -> Range<Int>? {
        tokens.indices.first { starts(tokens[$0...], words) }.map { $0..<$0 + words.count }
    }

    /// Errors from arithmetic do not contain a position.
    private static func blaming<T>(_ range: Range<Int>, _ work: () throws(InputProblem) -> T) throws(InputProblem) -> T {
        do { return try work() } catch { throw InputProblem(error.message, at: error.range ?? range) }
    }

    // MARK: Arithmetic

    struct Value {
        var number: Number
        var range: Range<Int>
        /// This value came directly from a percent sign. Thus "80 + 15%" can use it as a part of 80.
        var isPercent = false
    }

    private enum Pending { case symbol(Operator), negate, root, open }

    private static func strength(_ pending: Pending) -> Int {
        switch pending {
        case .open: 0
        case .symbol(.plus), .symbol(.minus): 1
        case .symbol(.times), .symbol(.divide), .symbol(.of), .symbol(.off): 2
        case .negate: 3
        case .symbol(.power): 4
        case .root: 5
        }
    }

    static func evaluate(_ tokens: ArraySlice<Token>, end: Int) throws(InputProblem) -> Value {
        var ignored = false
        return try evaluate(tokens, end: end, tookPercentOfLeft: &ignored)
    }

    /// Keeps values and operators in two lists. It applies an operator when a weaker operator follows.
    private static func evaluate(_ tokens: ArraySlice<Token>, end: Int, tookPercentOfLeft: inout Bool) throws(InputProblem) -> Value {
        var values: [Value] = []
        var pending: [(kind: Pending, token: Token)] = []
        var previous: Token?
        var needsValue = true

        func applyLast() throws(InputProblem) {
            let (kind, token) = pending.removeLast()
            var right = values.removeLast()
            switch kind {
            case .open: values.append(right)
            case .negate:
                right.number = -right.number
                right.range = token.range.lowerBound..<right.range.upperBound
                values.append(right)
            case .root:
                let number = right.number
                right.number = try blaming(right.range) { () throws(InputProblem) in try number.squareRoot() }
                right.range = token.range.lowerBound..<right.range.upperBound
                right.isPercent = false
                values.append(right)
            case .symbol(let symbol):
                let left = values.removeLast()
                if symbol == .off, !left.isPercent { throw InputProblem("“off” needs a percentage before it, as in 15% off 80.", at: left.range) }
                let isSum = symbol == .plus || symbol == .minus
                let isShare = isSum && right.isPercent && !left.isPercent
                if isShare { tookPercentOfLeft = true }
                let a = left.number, b = right.number
                let blamed = symbol == .divide ? right.range : token.range
                let number = try blaming(blamed) { () throws(InputProblem) in
                    switch symbol {
                    case .plus: try a + (isShare ? a * b : b)
                    case .minus: try a - (isShare ? a * b : b)
                    case .times, .of: try a * b
                    case .divide: try a / b
                    case .power: try a.raised(to: b)
                    case .off: try b - a * b
                    }
                }
                values.append(Value(number: number, range: left.range.lowerBound..<right.range.upperBound,
                                    isPercent: isSum && left.isPercent && right.isPercent))
            }
        }
        func push(_ symbol: Operator, _ token: Token) throws(InputProblem) {
            let mine = strength(.symbol(symbol))
            // This calculates powers from the right. 2^3^2 is 2^9.
            while let top = pending.last, strength(top.kind) > mine || (strength(top.kind) == mine && symbol != .power) { try applyLast() }
            pending.append((.symbol(symbol), token))
            needsValue = true
        }
        func finishValue() throws(InputProblem) {
            needsValue = false
            while case .root? = pending.last?.kind { try applyLast() }
        }

        for token in tokens {
            switch token.kind {
            case .number(let number):
                if !needsValue {
                    guard !Number.isDigit(token.text.first!) && token.text.first != "." else {
                        throw previous?.kind == .percent
                            ? InputProblem("Say what to do with the percentage, as in 15% of 80.", at: token.range)
                            : InputProblem("Something is missing before “\(token.text)”, such as + or *.", at: token.range)
                    }
                    try push(.times, token)
                }
                values.append(Value(number: number, range: token.range))
                try finishValue()
            case .open, .root:
                // 2(3 + 4) means 2 * (3 + 4).
                if !needsValue { try push(.times, token) }
                pending.append((token.kind == .open ? .open : .root, token))
            case .close:
                if needsValue {
                    throw previous?.kind == .open ? InputProblem("There is nothing inside these parentheses.", at: previous!.range.lowerBound..<token.range.upperBound)
                        : missingValue(after: previous, at: token)
                }
                while let top = pending.last, strength(top.kind) > 0 { try applyLast() }
                guard let open = pending.popLast() else { throw InputProblem("This closing parenthesis has no opening one.", at: token.range) }
                values[values.count - 1].range = open.token.range.lowerBound..<token.range.upperBound
                try finishValue()
            case .percent:
                guard !needsValue else { throw missingValue(after: previous, at: token) }
                let value = values.removeLast()
                guard !value.isPercent || previous?.kind != .percent else { throw InputProblem("One percent sign is enough.", at: token.range) }
                let number = try blaming(value.range) { () throws(InputProblem) in try value.number / Number(100) }
                values.append(Value(number: number, range: value.range.lowerBound..<token.range.upperBound, isPercent: true))
            case .symbol(let symbol):
                if !needsValue {
                    try push(symbol, token)
                } else if symbol == .minus {
                    pending.append((.negate, token))
                } else if symbol != .plus {
                    throw missingValue(after: previous, at: token)
                }
            case .equals: throw InputProblem("“=” can only be at the end.", at: token.range)
            case .word: throw InputProblem("“\(token.text.prefix(30))” is not a number or a sign.", at: token.range)
            }
            previous = token
        }

        if needsValue {
            guard let previous else { throw InputProblem("A number is missing here.", at: end..<end, isUnfinished: true) }
            throw InputProblem("A number is missing after “\(previous.text)”.", at: previous.range, isUnfinished: true)
        }
        while let top = pending.last {
            if case .open = top.kind { throw InputProblem("This parenthesis is never closed.", at: top.token.range, isUnfinished: true) }
            try applyLast()
        }
        return values[0]
    }

    private static func missingValue(after previous: Token?, at token: Token) -> InputProblem {
        guard let previous else { return InputProblem("A number is missing before “\(token.text)”.", at: token.range) }
        return InputProblem("A number is missing between “\(previous.text)” and “\(token.text)”.", at: previous.range.lowerBound..<token.range.upperBound)
    }
}
