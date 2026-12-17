import Foundation

/// An error in the input, in words for the user of the tool.
struct InputProblem: Error, Equatable {
    let message: String
    /// The characters of the input that cause the error.
    var range: Range<Int>?
    /// This is not an error yet, because the input is not complete.
    var isUnfinished = false

    init(_ message: String, at range: Range<Int>? = nil, isUnfinished: Bool = false) {
        self.message = message
        self.range = range
        self.isUnfinished = isUnfinished
    }
}

/// A decimal number with a maximum of 38 digits: `digits × 10^exponent`.
///
/// 0.1 + 0.2 is exactly 0.3. This does not use the `Decimal` type of Foundation. When `Decimal` multiplies very
/// small numbers, the result can be very large without an error (1e-100 × 1e-100 = 1e56). It also does not tell when
/// it loses digits.
struct Number: Sendable, Equatable {
    private(set) var isNegative = false
    /// Below 10^38, and never with a zero at the end. Thus equal numbers have equal fields.
    private(set) var digits: UInt128 = 0
    private(set) var exponent = 0
    /// False after a loss of digits, here or in a source of this number.
    private(set) var isExact = true

    static let maximumDigits = 38
    /// Numbers are from 10^-300 to 10^300.
    static let maximumOrder = 300
    static let zero = Number(0)
    static let tooLarge = InputProblem("The result is too large. Numbers can have up to \(maximumOrder) digits.")
    static let tooSmall = InputProblem("The result is too close to zero to work out.")
    static let divisionByZero = InputProblem("Dividing by zero has no answer.")

    static func == (left: Number, right: Number) -> Bool {
        left.digits == right.digits && left.exponent == right.exponent && left.isNegative == right.isNegative
    }

    init(_ value: Int) { self.init(compacting: UInt128(value.magnitude), exponent: 0, isNegative: value < 0, isExact: true) }

    /// For numbers in this code, such as "1609.344".
    init(literal text: String) {
        let characters = Array(text)
        var index = 0
        guard let number = try? Number.scan(characters, at: &index), index == characters.count else {
            preconditionFailure("\(text) is not a number")
        }
        self = number
    }

    /// Keeps the 15 digits that are correct in a Double. Nil if the value is not finite or is out of range.
    init?(_ value: Double) {
        guard value.isFinite else { return nil }
        let parts = String(format: "%.14e", abs(value)).split(separator: "e")
        guard parts.count == 2, let digits = UInt128(parts[0].filter { $0 != "." }), let exponent = Int(parts[1]) else { return nil }
        self.init(compacting: digits, exponent: exponent - 14, isNegative: value < 0, isExact: false)
        guard digits == 0 || abs(order) <= Self.maximumOrder else { return nil }
    }

    private init(compacting digits: UInt128, exponent: Int, isNegative: Bool, isExact: Bool) {
        self.isExact = isExact
        guard digits != 0 else { return }
        self.isNegative = isNegative
        self.digits = digits
        self.exponent = exponent
        while self.digits >= Self.power(Self.maximumDigits) { dropDigits(1) }
        while self.digits % 10 == 0 {
            self.digits /= 10
            self.exponent += 1
        }
    }

    private init(checking digits: UInt128, exponent: Int, isNegative: Bool, isExact: Bool) throws(InputProblem) {
        self.init(compacting: digits, exponent: exponent, isNegative: isNegative, isExact: isExact)
        guard !isZero else { return }
        guard order <= Self.maximumOrder else { throw Self.tooLarge }
        guard order >= -Self.maximumOrder else { throw Self.tooSmall }
    }

    // MARK: Parts

    var isZero: Bool { digits == 0 }
    var digitCount: Int { Self.count(digits) }
    /// The number of digits before the decimal point. Zero or less for numbers below 0.1.
    var order: Int { exponent + digitCount }
    var isWhole: Bool { exponent >= 0 }
    var double: Double { Double("\(isNegative ? "-" : "")\(digits)e\(exponent)") ?? .nan }
    var magnitude: Number { var copy = self; copy.isNegative = false; return copy }

    var int: Int? {
        guard isWhole, order <= 18 else { return nil }
        let value = Int(digits * Self.power(exponent))
        return isNegative ? -value : value
    }

    private static let powers: [UInt128] = (0..<maximumDigits).reduce(into: [1]) { list, _ in list.append(list[list.count - 1] * 10) }
    private static func power(_ exponent: Int) -> UInt128 { powers[exponent] }

    private static func count(_ digits: UInt128) -> Int {
        // 1233 / 4096 is a little less than log10(2).
        let guess = ((UInt128.bitWidth - digits.leadingZeroBitCount) * 1233) >> 12
        return guess <= maximumDigits && digits >= power(guess) ? guess + 1 : max(guess, 1)
    }

    /// Rounds a half away from zero.
    private mutating func dropDigits(_ count: Int) {
        guard count > 0, digits != 0 else { return }
        exponent += count
        guard count <= Self.maximumDigits else { digits = 0; isExact = false; return }
        let (whole, rest) = digits.quotientAndRemainder(dividingBy: Self.power(count))
        digits = whole + (rest >= Self.power(count) - rest ? 1 : 0)
        if rest != 0 { isExact = false }
    }

    // MARK: Arithmetic

    static prefix func - (number: Number) -> Number {
        var copy = number
        if !copy.isZero { copy.isNegative.toggle() }
        return copy
    }

    static func + (left: Number, right: Number) throws(InputProblem) -> Number {
        let isExact = left.isExact && right.isExact
        if left.isZero || right.isZero {
            var sum = left.isZero ? right : left
            sum.isExact = isExact
            return sum
        }
        var (high, low) = left.exponent >= right.exponent ? (left, right) : (right, left)
        let shift = min(high.exponent - low.exponent, maximumDigits - high.digitCount)
        high.digits *= power(shift)
        high.exponent -= shift
        low.dropDigits(high.exponent - low.exponent)
        let stayedExact = isExact && low.isExact
        if high.isNegative == low.isNegative {
            return try Number(checking: high.digits + low.digits, exponent: high.exponent, isNegative: high.isNegative, isExact: stayedExact)
        }
        let isHighLarger = high.digits >= low.digits
        // The last digits of rounded numbers are not correct. Thus 1/3*3 - 1 is zero.
        let difference = isHighLarger ? high.digits - low.digits : low.digits - high.digits
        if !stayedExact, high.digitCount > 30, difference < 1_000 { return try Number(checking: 0, exponent: 0, isNegative: false, isExact: false) }
        return try Number(checking: difference, exponent: high.exponent,
                          isNegative: isHighLarger ? high.isNegative : low.isNegative, isExact: stayedExact)
    }

    static func - (left: Number, right: Number) throws(InputProblem) -> Number { try left + -right }

    static func * (left: Number, right: Number) throws(InputProblem) -> Number {
        let isNegative = left.isNegative != right.isNegative, isExact = left.isExact && right.isExact
        let product = left.digits.multipliedFullWidth(by: right.digits)
        let extra = left.digitCount + right.digitCount - maximumDigits
        guard extra > 0 else {
            return try Number(checking: product.low, exponent: left.exponent + right.exponent, isNegative: isNegative, isExact: isExact)
        }
        let (whole, rest) = power(extra).dividingFullWidth(product)
        return try Number(checking: whole + (rest >= power(extra) - rest ? 1 : 0), exponent: left.exponent + right.exponent + extra,
                          isNegative: isNegative, isExact: isExact && rest == 0)
    }

    static func / (left: Number, right: Number) throws(InputProblem) -> Number {
        guard !right.isZero else { throw divisionByZero }
        let isExact = left.isExact && right.isExact
        guard !left.isZero else { return Number(compacting: 0, exponent: 0, isNegative: false, isExact: isExact) }
        // This adds sufficient zeros to the left value. Thus the result has 37 or 38 digits.
        let padding = maximumDigits - left.digitCount, scale = right.digitCount - 1
        let wide = (left.digits * power(padding)).multipliedFullWidth(by: power(scale))
        let (whole, rest) = right.digits.dividingFullWidth(wide)
        return try Number(checking: whole + (rest >= right.digits - rest ? 1 : 0), exponent: left.exponent - padding - scale - right.exponent,
                          isNegative: left.isNegative != right.isNegative, isExact: isExact && rest == 0)
    }

    func raised(to power: Number) throws(InputProblem) -> Number {
        if let count = power.int {
            guard count < 0 else { return try raised(to: count) }
            guard !isZero else { throw Self.divisionByZero }
            do {
                return try Number(1) / raised(to: -count)
            } catch {
                throw error == Self.tooLarge ? Self.tooSmall : error == Self.tooSmall ? Self.tooLarge : error
            }
        }
        if power == Number(literal: "0.5") { return try squareRoot() }
        guard !isNegative || power.isWhole else { throw InputProblem("A negative number has no such power.") }
        guard !isZero || !power.isNegative else { throw Self.divisionByZero }
        let result = pow(double, power.double)
        guard let number = Number(result) else { throw Self.tooLarge }
        if number.isZero && !isZero { throw Self.tooSmall }
        return number
    }

    private func raised(to count: Int) throws(InputProblem) -> Number {
        var result = Number(1), base = self, left = count
        while true {
            if left & 1 == 1 { result = try result * base }
            left >>= 1
            if left == 0 { return result }
            base = try base * base
        }
    }

    func squareRoot() throws(InputProblem) -> Number {
        guard !isNegative else { throw InputProblem("A negative number has no square root.") }
        guard !isZero, var root = Number(double.squareRoot()) else { return self }
        for _ in 0..<3 { root = try (root + self / root) / Number(2) }
        // Roots without a remainder are exact.
        var short = root.rounded(to: Self.maximumDigits / 2)
        short.isExact = isExact
        return try short * short == self ? short : root
    }

    func rounded(to count: Int) -> Number {
        var copy = self
        copy.dropDigits(digitCount - count)
        return Number(compacting: copy.digits, exponent: copy.exponent, isNegative: isNegative, isExact: copy.isExact)
    }

    // MARK: Writing

    /// Exact numbers show all digits. This rounds other numbers to `places` digits, but never to the left of the
    /// decimal point.
    func text(places: Int = 15, grouped: Bool = true) -> String {
        let number = isExact ? self : rounded(to: max(places, min(order, Self.maximumDigits)))
        guard !number.isZero else { return "0" }
        let sign = number.isNegative ? "-" : "", digits = String(number.digits), order = number.order
        if order > Self.maximumDigits || order < -9 {
            return sign + digits.prefix(1) + (digits.count > 1 ? "." + digits.dropFirst() : "") + "e\(order - 1)"
        }
        if order <= 0 { return sign + "0." + String(repeating: "0", count: -order) + digits }
        let whole = digits.prefix(order) + String(repeating: "0", count: max(order - digits.count, 0))
        let part = digits.dropFirst(order)
        return sign + (grouped ? Self.grouped(String(whole)) : String(whole)) + (part.isEmpty ? "" : "." + part)
    }

    private static func grouped(_ digits: String) -> String {
        var result = ""
        for (index, digit) in digits.enumerated() {
            if index > 0, (digits.count - index).isMultiple(of: 3) { result.append(",") }
            result.append(digit)
        }
        return result
    }

    // MARK: Reading

    /// Some characters between "0" and "9" are not digits, such as the emoji 1️⃣.
    static func isDigit(_ character: Character) -> Bool { character.isASCII && ("0"..."9").contains(character) }

    /// Reads the number that starts at `index`, such as "1,234.5", ".5" or "2e6". Then it moves `index` to the end
    /// of the number.
    /// A point is always the decimal point. Commas only divide groups of digits, as in 1,234,567 or 12,34,567.
    static func scan(_ text: [Character], at index: inout Int) throws(InputProblem) -> Number {
        let start = index
        var groups = [0], digits: UInt128 = 0, exponent = 0, isExact = true
        var separators = Set<Character>()

        func digit(at place: Int) -> UInt128? {
            place < text.count && isDigit(text[place]) ? UInt128(text[place].asciiValue! - 48) : nil
        }
        func add(_ digit: UInt128, isFraction: Bool) {
            if digits < power(maximumDigits - 1) {
                digits = digits * 10 + digit
                if isFraction { exponent -= 1 }
            } else {
                if digit != 0 { isExact = false }
                if !isFraction { exponent += 1 }
            }
        }

        while index < text.count {
            if let next = digit(at: index) {
                add(next, isFraction: false)
                groups[groups.count - 1] += 1
                index += 1
            } else if groups[0] > 0, ",_\u{A0}\u{202F}\u{2009}".contains(text[index]), digit(at: index + 1) != nil {
                separators.insert(text[index])
                groups.append(0)
                index += 1
            } else {
                break
            }
        }
        var hasFraction = false
        if index < text.count, text[index] == ".", groups[0] > 0 || digit(at: index + 1) != nil {
            index += 1
            while let next = digit(at: index) {
                add(next, isFraction: true)
                hasFraction = true
                index += 1
            }
            if index < text.count, ".,".contains(text[index]), digit(at: index + 1) != nil {
                let mark = text[index]
                while index < text.count, isDigit(text[index]) || ".,".contains(text[index]) { index += 1 }
                throw InputProblem(mark == "." ? "This has two decimal points." : "Use a point for decimals and commas for thousands, as in 1,234.56.",
                              at: start..<index)
            }
        }
        guard groups[0] > 0 || hasFraction else { throw InputProblem("This is not a number.", at: start..<min(start + 1, text.count)) }
        if groups.count > 1, separators != ["_"] {
            let middle = groups.dropFirst().dropLast()
            guard groups[0] <= 3, groups.last == 3, middle.allSatisfy({ $0 == 3 }) || (groups[0] <= 2 && middle.allSatisfy { $0 == 2 }) else {
                throw InputProblem("Commas go between thousands, as in 1,234. For decimals, use a point, as in 1.5.", at: start..<index)
            }
        }
        if index < text.count, "eE".contains(text[index]) {
            var end = index + 1
            let hasSign = end < text.count && "+-−".contains(text[end])
            if hasSign { end += 1 }
            let first = end
            while digit(at: end) != nil { end += 1 }
            if end > first, end == text.count || !text[end].isLetter {
                let size = Int(String(text[first..<end])) ?? .max
                index = end
                guard size < 100_000 else { throw InputProblem("This number is too large or too small.", at: start..<index) }
                exponent += hasSign && text[first - 1] != "+" ? -size : size
            }
        }
        do {
            return try Number(checking: digits, exponent: exponent, isNegative: false, isExact: isExact)
        } catch {
            throw InputProblem("This number is too large or too small.", at: start..<index)
        }
    }
}
