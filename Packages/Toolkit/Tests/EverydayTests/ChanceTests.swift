import Testing
@testable import Everyday

/// SplitMix64. Thus the test gives the same result each day.
struct FixedGenerator: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var value = state
        value = (value ^ (value >> 30)) &* 0xBF58_476D_1CE4_E5B9
        value = (value ^ (value >> 27)) &* 0x94D0_49BB_1331_11EB
        return value ^ (value >> 31)
    }
}

@Test(arguments: [2] + Chance.sides) func everySideIsEquallyLikely(sides: Int) {
    var generator = FixedGenerator(state: 7)
    var counts = Array(repeating: 0, count: sides)
    let rolls = 100_000
    for value in Chance.roll(sides == 2 ? .coin : .dice, count: rolls, sides: sides, using: &generator).values { counts[value - 1] += 1 }
    let expected = Double(rolls) / Double(sides)
    let distance = counts.reduce(0) { $0 + (Double($1) - expected) * (Double($1) - expected) / expected }
    // Five standard deviations above the mean of the chi-squared distribution.
    #expect(distance < Double(sides - 1) + 5 * (2 * Double(sides - 1)).squareRoot(), "\(counts)")
}

@Test func theSystemGeneratorReachesEverySide() {
    for sides in Chance.sides {
        let values = Chance.roll(.dice, count: 20_000, sides: sides).values
        #expect(Set(values) == Set(1...sides))
    }
    #expect(Set(Chance.roll(.coin, count: 1000, sides: 20).values) == [1, 2])
}

@Test func resultsAreDescribed() {
    let dice = Chance.Throw(kind: .dice, sides: 6, values: [3, 5]), die = Chance.Throw(kind: .dice, sides: 20, values: [17])
    let coins = Chance.Throw(kind: .coin, sides: 2, values: [1, 2, 1]), coin = Chance.Throw(kind: .coin, sides: 2, values: [2])
    #expect([dice, die, coins, coin].map(\.summary) == ["Total 8", "Rolled 17", "2 heads, 1 tails", "Tails"])
    #expect([dice, die, coins, coin].map(ChanceView.copied) == ["3 + 5 = 8", "17", "Heads, tails, heads", "Tails"])
}
