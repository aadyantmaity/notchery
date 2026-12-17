import Foundation

extension RandomNumberGenerator {
    /// Each number below `bound` has the same probability. This ignores the values that would change the
    /// probability.
    /// The code is here and not in the Swift library. Thus a seed gives the same result with all versions of Swift.
    mutating func number(below bound: Int) -> Int {
        precondition(bound > 0)
        let bound = UInt64(bound)
        let leftover = (UInt64.max % bound + 1) % bound
        var value = next()
        while value > UInt64.max - leftover { value = next() }
        return Int(value % bound)
    }

    mutating func number(in range: ClosedRange<Int>) -> Int { range.lowerBound + number(below: range.count) }
    mutating func pick<T>(_ choices: [T]) -> T { choices[number(below: choices.count)] }
}

/// SplitMix64. The same seed always gives the same numbers. Use it only for example data and never for secrets.
struct SeededGenerator: RandomNumberGenerator {
    private var state: UInt64

    init(seed: UInt64) { state = seed }

    /// All text can be a seed. `Hasher` gives a different result each time the app starts. Thus this uses FNV-1a.
    init(seed text: String) {
        state = text.utf8.reduce(0xCBF2_9CE4_8422_2325) { ($0 ^ UInt64($1)) &* 0x0000_0100_0000_01B3 }
    }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var value = state
        value = (value ^ (value >> 30)) &* 0xBF58_476D_1CE4_E5B9
        value = (value ^ (value >> 27)) &* 0x94D0_49BB_1331_11EB
        return value ^ (value >> 31)
    }
}
