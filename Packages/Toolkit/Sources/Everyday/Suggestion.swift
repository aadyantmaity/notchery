import Core
import Foundation

/// The score of each tool for the copied text. The app never suggests a score below 0.5.
enum Suggestion {
    // MARK: Calculator

    static func calculator(_ input: ToolInput) -> Double {
        guard let text = input.trimmedText(limit: 300), !text.contains(where: \.isNewline), text.contains(where: Number.isDigit),
              let tokens = try? Calculator.tokens(text), isReadable(text) else { return 0 }
        let isQuestion = tokens.contains { if case .word = $0.kind { true } else { false } }
        if isQuestion { return 0.95 }

        // Numbers such as 007 and 01 are parts of dates, phone numbers and codes.
        let numbers = tokens.filter { if case .number = $0.kind { true } else { false } }
        if numbers.contains(where: { $0.text.count > 1 && $0.text.first == "0" && $0.text.dropFirst().first?.isNumber == true }) { return 0 }

        var strong = false, weak = false
        for (index, token) in tokens.enumerated() {
            let before = index > 0 ? tokens[index - 1] : nil, after = index + 1 < tokens.count ? tokens[index + 1] : nil
            switch token.kind {
            case .open:
                // The user can type 2(3 + 4). But copied text of this form is usually f(x) or a phone number.
                if let before, isValueEnd(before) { return 0 }
            case .symbol(let symbol):
                guard let before, let after, isValueEnd(before) else {
                    if symbol == .plus { return 0 }
                    continue
                }
                let isSpaced = before.range.upperBound < token.range.lowerBound && token.range.upperBound < after.range.lowerBound
                switch symbol {
                case .plus, .power: strong = true
                // 1920 × 1080 is a size.
                case .times: if token.text.hasPrefix("*") || token.text == "times" { strong = true }
                // 10-15, 24/7 and 1/15/2024 have no spaces.
                // 10 - 12 and 2020 - 2024 are ranges.
                case .minus:
                    let isRange = if tokens.count == 3, case .number(let low) = before.kind, case .number(let high) = after.kind { low.double < high.double } else { false }
                    if isSpaced, !isRange { weak = true }
                case .divide: if isSpaced { weak = true }
                // Not "page 3 of 5".
                case .of, .off: if before.kind == .percent { return 0.95 }
                }
            default: break
            }
        }
        if strong { return 0.9 }
        guard weak, !looksLikeDateOrPhone(numbers.map(\.text)) else { return 0 }
        return 0.6
    }

    /// A division by zero is also a calculation, and the tool tells the user about it.
    private static func isReadable(_ text: String) -> Bool {
        do {
            _ = try Calculator.answer(text)
            return true
        } catch {
            return [Number.divisionByZero, Number.tooLarge, Number.tooSmall].contains { $0.message == error.message }
        }
    }

    private static func isValueEnd(_ token: Calculator.Token) -> Bool {
        switch token.kind {
        case .number, .close, .percent: true
        default: false
        }
    }

    /// 15 - 1 - 2024, 2024 / 1 / 15, and 555 - 1234.
    private static func looksLikeDateOrPhone(_ numbers: [String]) -> Bool {
        let counts = numbers.map(\.count)
        if counts.count >= 2, counts.suffix(2) == [3, 4] { return true }
        guard numbers.count == 3 else { return false }
        let values = numbers.compactMap { Int($0) }
        return values.count == 3 && values.count { (1900...2100).contains($0) } == 1 && values.count { (1...31).contains($0) } == 2
    }

    // MARK: The others

    /// Only for a quantity with two units, as in "5 mi in km".
    static func units(_ input: ToolInput) -> Double {
        guard let text = input.trimmedText(limit: 100), text.contains(where: Number.isDigit), let query = try? UnitQuery(text) else { return 0 }
        guard let from = query.from, let to = query.to, from != to, (try? from.convert(query.amount, to: to)) != nil else { return 0 }
        return 0.95
    }

    static func days(_ input: ToolInput) -> Double {
        guard let text = input.trimmedText(limit: 120) else { return 0 }
        return Day.pair(text) != nil ? 0.75 : 0
    }

    /// A word count is useful from approximately one hundred words of normal text. Other tools are better for code
    /// and data.
    static func words(_ input: ToolInput) -> Double {
        guard let text = input.text else { return 0 }
        let start = Array(text.utf8.prefix(3000))
        guard start.contains(where: { $0 > 0x20 }) else { return 0 }
        guard start.count >= 600, isProse(start) else { return 0 }
        return start.count == 3000 ? 0.55 : 0.5
    }

    static func isProse(_ bytes: [UInt8]) -> Bool {
        var letters = 0, spaces = 0, digits = 0, code = 0, other = 0
        for byte in bytes {
            switch byte {
            case 0x80...: other += 1
            case 0x41...0x5A, 0x61...0x7A: letters += 1
            case 0x20, 0x09, 0x0A, 0x0D: spaces += 1
            case 0x30...0x39: digits += 1
            case _ where "{}[]<>=;_|\\/`$#&*+~^@".utf8.contains(byte): code += 1
            default: break
            }
        }
        guard digits * 12 < bytes.count, code * 50 < bytes.count else { return false }
        // Chinese and Thai have no spaces. English has one space for each five or six letters.
        return other * 2 > bytes.count || (spaces * 12 > bytes.count && spaces * 3 < bytes.count && (letters + other) * 10 > bytes.count * 7)
    }
}
