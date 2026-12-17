import Foundation

/// Passwords and random strings. They are only in memory. Never log them, save them or write them to a file.
/// Outside tests, use `SystemRandomNumberGenerator`. On a Mac, this is the secure generator of the system.
struct PasswordRecipe: Equatable, Sendable {
    static let lengths = 8...64
    static let lookalikes = Set("Il1|O0o")

    var length = 20
    var hasUppercase = true
    var hasLowercase = true
    var hasDigits = true
    var hasSymbols = true
    var avoidsLookalikes = false

    /// The characters of each type that is on.
    var kinds: [[Character]] {
        [
            hasUppercase ? "ABCDEFGHIJKLMNOPQRSTUVWXYZ" : "",
            hasLowercase ? "abcdefghijklmnopqrstuvwxyz" : "",
            hasDigits ? "0123456789" : "",
            hasSymbols ? "!@#$%^&*-_=+?.:" : "",
        ]
        .map { $0.filter { !avoidsLookalikes || !Self.lookalikes.contains($0) } }
        .filter { !$0.isEmpty }
    }

    /// This has a minimum of one character of each type. Nil if all types are off.
    func password(using generator: inout some RandomNumberGenerator) -> String? {
        let kinds = kinds
        guard !kinds.isEmpty else { return nil }
        let length = min(max(length, Self.lengths.lowerBound), Self.lengths.upperBound)
        while true {
            // A full restart keeps the same probability for all permitted passwords. To put one character of each
            // type first would change it.
            let password = RandomString.make(length: length, from: kinds.flatMap { $0 }, using: &generator)
            if kinds.allSatisfy({ kind in password.contains { kind.contains($0) } }) { return password }
        }
    }

    /// This value is exact, because all permitted passwords have the same probability.
    var bits: Double {
        let sizes = kinds.map { Double($0.count) }
        guard !sizes.isEmpty else { return 0 }
        let total = sizes.reduce(0, +)
        // Counts all strings. Then it subtracts the strings that do not have all types.
        var share = 0.0
        for subset in 0..<(1 << sizes.count) {
            let missing = sizes.indices.filter { subset >> $0 & 1 == 1 }
            let rest = total - missing.reduce(0) { $0 + sizes[$1] }
            share += (missing.count % 2 == 0 ? 1 : -1) * pow(rest / total, Double(length))
        }
        return Double(length) * log2(total) + log2(share)
    }
}

enum RandomString {
    static let lengths = 1...512

    enum Alphabet: Hashable, Sendable, CaseIterable {
        case alphanumeric, hex, digits, custom

        func characters(custom: String) -> [Character] {
            switch self {
            case .alphanumeric: Array("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789")
            case .hex: Array("0123456789abcdef")
            case .digits: Array("0123456789")
            case .custom: RandomString.distinct(custom)
            }
        }
    }

    /// Each character occurs one time. Thus a repeated character does not have a higher probability. This ignores
    /// spaces.
    static func distinct(_ text: String) -> [Character] {
        var seen = Set<Character>()
        return text.filter { !$0.isWhitespace && seen.insert($0).inserted }
    }

    static func make(length: Int, from characters: [Character], using generator: inout some RandomNumberGenerator) -> String {
        guard !characters.isEmpty else { return "" }
        return String((0..<length).map { _ in generator.pick(characters) })
    }

    static func bits(length: Int, characters: Int) -> Double { characters > 1 ? Double(length) * log2(Double(characters)) : 0 }
}

/// An estimate of the strength of a password. It gives low values, because an incorrect "strong" causes more damage.
struct PasswordStrength: Equatable, Sendable {
    enum Level: Comparable, Sendable { case veryWeak, weak, fair, strong }
    enum Weakness: String, CaseIterable, Sendable {
        case common = "a very common password or word"
        case sequence = "a run such as 1234 or qwerty"
        case repeats = "repeated characters"
        case year = "a year"
        case word = "what looks like a word or name"
    }

    let bits: Double
    let weaknesses: [Weakness]

    var level: Level { Self.level(bits: bits) }

    static func level(bits: Double) -> Level {
        switch bits {
        case ..<28: .veryWeak
        case ..<45: .weak
        case ..<70: .fair
        default: .strong
        }
    }

    var summary: String {
        let verdict = switch level {
        case .veryWeak: "Very easy to guess"
        case .weak: "Easy to guess for someone who tries"
        case .fair: "Fair, but longer would be better"
        case .strong: "Looks hard to guess"
        }
        guard !weaknesses.isEmpty else { return verdict + "." }
        return verdict + ". Has \(weaknesses.map(\.rawValue).formatted(.list(type: .and).locale(Locale(identifier: "en_US"))))."
    }

    static let caveat = "Only an estimate. It cannot tell if a password has leaked, is used elsewhere, or is about you."

    /// Finds the easiest way to make the password from words, sequences, years and single characters.
    init(of password: String) {
        let characters = Array(password.prefix(128))
        guard !characters.isEmpty else { bits = 0; weaknesses = []; return }

        // "abcabcabc" is only a little stronger than "abc".
        if let unit = Self.repeatedUnit(characters) {
            let once = Self(of: String(characters.prefix(unit)))
            bits = once.bits + log2(Double(characters.count / unit))
            weaknesses = Weakness.allCases.filter { $0 == .repeats || once.weaknesses.contains($0) }
            return
        }

        let plain = characters.map { Self.plainLetter($0) }
        let single = Self.bitsPerCharacter(characters)
        var cost = [0.0] + Array(repeating: Double.infinity, count: characters.count)
        var step = Array(repeating: (from: 0, weakness: Weakness?.none), count: characters.count + 1)
        for start in characters.indices {
            func offer(_ end: Int, _ bits: Double, _ weakness: Weakness?) {
                guard cost[start] + bits < cost[end] else { return }
                cost[end] = cost[start] + bits
                step[end] = (start, weakness)
            }
            offer(start + 1, Self.isSeparator(characters[start]) ? min(single, 3) : single, nil)
            for end in (start + 3)..<max(characters.count + 1, start + 4) where end <= characters.count {
                let part = characters[start..<end], length = Double(end - start)
                if end - start <= Self.longestCommon, Self.common.contains(String(plain[start..<end])) {
                    offer(end, 8 + Self.variationBits(part), .common)
                }
                if Set(part).count == 1 { offer(end, single + log2(length), .repeats) }
                if Self.isSequence(part) { offer(end, 5 + log2(length), .sequence) }
                if end - start == 4, let year = Int(String(part)), (1900...2049).contains(year) { offer(end, 7, .year) }
            }
            if let (end, bits) = Self.joinedWords(characters, from: start) { offer(end, bits, .word) }
            if let end = Self.wordEnd(characters, from: start) {
                // A word of eight letters or fewer is one of approximately 16,000 words.
                let length = Double(end - start)
                offer(end, (length <= 8 ? min(length * 2.5, 14) : length * 2.5) + Self.variationBits(characters[start..<end]), .word)
            }
        }
        bits = cost[characters.count]
        var found = Set<Weakness>()
        var position = characters.count
        while position > 0 {
            if let weakness = step[position].weakness { found.insert(weakness) }
            position = step[position].from
        }
        weaknesses = Weakness.allCases.filter(found.contains)
    }

    // MARK: Parts

    private static func bitsPerCharacter(_ characters: [Character]) -> Double {
        var pool = 0.0
        if characters.contains(where: { $0.isASCII && $0.isLowercase }) { pool += 26 }
        if characters.contains(where: { $0.isASCII && $0.isUppercase }) { pool += 26 }
        if characters.contains(where: { $0.isASCII && $0.isNumber }) { pool += 10 }
        if characters.contains(where: { $0.isASCII && !$0.isLetter && !$0.isNumber }) { pool += 33 }
        if characters.contains(where: { !$0.isASCII }) { pool += 100 }
        return log2(pool)
    }

    private static func isSeparator(_ character: Character) -> Bool { " -_.".contains(character) }

    private static func repeatedUnit(_ characters: [Character]) -> Int? {
        guard characters.count >= 2 else { return nil }
        return (1...characters.count / 2).first { unit in
            characters.count % unit == 0 && characters.indices.dropFirst(unit).allSatisfy { characters[$0] == characters[$0 - unit] }
        }
    }

    /// Removes capital letters and replacements such as @ for a.
    private static func plainLetter(_ character: Character) -> Character {
        switch character {
        case "@", "4": "a"
        case "3": "e"
        case "1", "!": "i"
        case "0": "o"
        case "$", "5": "s"
        case "7": "t"
        default: character.lowercased().first ?? character
        }
    }

    /// Capital letters and replacements add only a little, because there are few usual ones.
    private static func variationBits(_ part: ArraySlice<Character>) -> Double {
        let hasCapitals = part.contains(where: \.isUppercase) && part.contains(where: \.isLowercase)
        let hasSwaps = part.contains(where: \.isLetter) && part.contains { !$0.isLetter }
        return (hasCapitals ? 1 : 0) + (hasSwaps ? 2 : 0)
    }

    /// The rows, and usual patterns that go up and down on the keyboard.
    private static let keyboardRows = ["1234567890", "qwertyuiop", "asdfghjkl", "zxcvbnm", "1qaz2wsx3edc4rfv5tgb6yhn7ujm",
                                       "qazwsxedcrfvtgbyhnujm", "1q2w3e4r5t6y7u8i9o0p", "q1w2e3r4t5y6u7i8o9p0",
                                       "zaq1xsw2cde3vfr4bgt5nhy6mju7", "zaqxswcdevfrbgtnhymju"].flatMap { [$0, String($0.reversed())] }

    /// The digit on the same key as a symbol, on a US keyboard.
    private static let unshifted: [Character: Character] = Dictionary(uniqueKeysWithValues: zip("!@#$%^&*()", "1234567890"))

    /// Words without spaces between them, such as "MyDogHasFleas". Returns the end and the bits.
    private static func joinedWords(_ characters: [Character], from start: Int) -> (end: Int, bits: Double)? {
        func isLetter(_ index: Int) -> Bool { characters[index].isASCII && characters[index].isLetter }
        guard isLetter(start), start == 0 || !isLetter(start - 1) else { return nil }
        var end = start, words = 0, bits = 0.0
        while end < characters.count, isLetter(end) {
            let first = end
            end += 1
            while end < characters.count, isLetter(end), characters[end].isLowercase { end += 1 }
            let length = end - first
            if length > 1, !characters[first..<end].contains(where: { "aeiouyAEIOUY".contains($0) }) { return nil }
            words += 1
            bits += length == 1 ? 4 : length <= 3 ? 9 : length <= 8 ? 14 : Double(length) * 2.5
        }
        // A short text can look like words by chance.
        return words >= 2 && end - start >= 8 && end - start >= words * 3 ? (end, bits) : nil
    }

    private static func isSequence(_ part: ArraySlice<Character>) -> Bool {
        // The longest pattern has 28 keys. This limit keeps long passwords fast.
        if (4...28).contains(part.count) {
            let keys = String(part.map { unshifted[$0] ?? $0 }).lowercased()
            if keyboardRows.contains(where: { $0.contains(keys) }) { return true }
        }
        let codes = part.compactMap { $0.isLetter || $0.isNumber ? $0.lowercased().unicodeScalars.first?.value : nil }.map(Int.init)
        guard codes.count == part.count else { return false }
        let steps = Set(zip(codes, codes.dropFirst()).map { $1 - $0 })
        return steps == [1] || steps == [-1]
    }

    /// The end of a full group of letters that looks like a word. It has the form of a word and a normal quantity of
    /// vowels.
    private static func wordEnd(_ characters: [Character], from start: Int) -> Int? {
        func isLetter(_ index: Int) -> Bool { characters[index].isASCII && characters[index].isLetter }
        guard isLetter(start), start == 0 || !isLetter(start - 1) else { return nil }
        var end = start
        while end < characters.count, isLetter(end) { end += 1 }
        let run = characters[start..<end]
        let tail = run.dropFirst()
        guard run.count >= 4, tail.allSatisfy(\.isLowercase) || run.allSatisfy(\.isUppercase) else { return nil }
        let vowels = Double(run.count { "aeiouyAEIOUY".contains($0) }) / Double(run.count)
        return (0.2...0.7).contains(vowels) ? end : nil
    }

    private static let longestCommon = common.map(\.count).max() ?? 0

    /// From public lists of the most common passwords. They are in lowercase and without replacements.
    private static let common = Set("""
        password passw passwd pass qwerty qwertz azerty letmein welcome admin administrator login root master monkey dragon \
        football baseball basketball soccer hockey sunshine princess iloveyou love lovely superman batman spiderman pokemon \
        trustnoi shadow michael jennifer jordan michelle daniel thomas robert charlie andrew joshua matthew ashley jessica \
        amanda nicole hannah hunter killer pepper ginger buster tigger summer winter spring autumn freedom whatever secret \
        computer internet google apple samsung facebook starwars hello access flower cheese cookie chocolate banana orange \
        purple silver golden yellow diamond mustang ferrari porsche corvette harley yankees lakers liverpool arsenal chelsea \
        barcelona london america canada maggie bailey snoopy peanut butterfly angel angels heaven jesus christ blessed family \
        friends forever lucky money nothing changeme default guest test testing user temp zxcvbnm asdfgh asdf abc qazwsx \
        matrix phoenix eagle eagles falcon tiger lion wolf bear horse ninja samurai warrior wizard magic merlin gandalf \
        january february march april june july august september october november december monday friday sunday
        """.split(separator: " ").map(String.init))
}
