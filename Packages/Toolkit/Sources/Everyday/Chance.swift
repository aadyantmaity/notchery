import Foundation

/// Coins and dice.
enum Chance {
    enum Kind: Hashable, Sendable { case coin, dice }

    static let counts = 1...20
    static let sides = [4, 6, 8, 10, 12, 20, 100]

    struct Throw: Equatable, Sendable {
        let kind: Kind
        let sides: Int
        /// From 1 to `sides`. For a coin, 1 is heads and 2 is tails.
        let values: [Int]

        var total: Int { values.reduce(0, +) }
        var heads: Int { values.count { $0 == 1 } }

        var summary: String {
            switch kind {
            case .coin:
                if values.count == 1 { return heads == 1 ? "Heads" : "Tails" }
                return "\(heads) heads, \(values.count - heads) tails"
            case .dice: return values.count == 1 ? "Rolled \(total)" : "Total \(total)"
            }
        }
    }

    /// `Int.random(in:using:)` ignores the values that would change the probability. Thus all sides have the same
    /// probability.
    /// The app always uses the secure generator of the system.
    static func roll(_ kind: Kind, count: Int, sides: Int, using generator: inout some RandomNumberGenerator) -> Throw {
        let sides = kind == .coin ? 2 : sides
        return Throw(kind: kind, sides: sides, values: (0..<count).map { _ in Int.random(in: 1...sides, using: &generator) })
    }

    static func roll(_ kind: Kind, count: Int, sides: Int) -> Throw {
        var generator = SystemRandomNumberGenerator()
        return roll(kind, count: count, sides: sides, using: &generator)
    }
}
