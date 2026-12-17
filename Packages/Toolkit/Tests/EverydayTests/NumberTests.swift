import Core
import Foundation
import Testing
@testable import Everyday

private func n(_ text: String) -> Number { text.hasPrefix("-") ? -Number(literal: String(text.dropFirst())) : Number(literal: text) }

@Test func sumsAreExact() throws {
    #expect(try n("0.1") + n("0.2") == n("0.3"))
    #expect(try n("1e100") * n("1e100") == n("1e200"))
    #expect(try n("1e-100") * n("1e-100") == n("1e-200"))
    #expect(try (n("1") / n("8")).text() == "0.125")
    #expect(try (n("1") / n("8")).isExact)
    #expect(try !(n("1") / n("3")).isExact)
    #expect(try n("5") - n("5") == .zero)
    #expect(try n("1e37") - n("1") == n("9999999999999999999999999999999999999"))
    #expect(try !(n("1e100") + n("1")).isExact)
    #expect(try n("1e100") + n("1") == n("1e100"))
}

/// Compares with the integer arithmetic of Swift.
@Test func randomSumsMatchIntegers() throws {
    for _ in 0..<20_000 {
        let a = Int.random(in: -3_000_000_000...3_000_000_000), b = Int.random(in: -3_000_000_000...3_000_000_000)
        let shift = Int.random(in: -20...20)
        let scale = try Number(10).raised(to: Number(shift))
        let x = try Number(a) * scale, y = try Number(b) * scale
        #expect(try x + y == Number(a + b) * scale)
        #expect(try x - y == Number(a - b) * scale)
        #expect(try x * y == Number(a * b) * scale * scale)
        if b != 0 {
            #expect(try x * y / y == x)
            #expect(try (x / y).rounded(to: 30) * y - x == .zero || abs(((x / y) * y - x).double) <= abs(x.double) * 1e-30)
        }
    }
}

/// Compares with the `Decimal` type of Foundation, where its results are correct.
@Test func longProductsAndQuotientsMatchDecimal() throws {
    let locale = Locale(identifier: "en_US_POSIX")
    for _ in 0..<5_000 {
        let a = Int.random(in: 1 ... .max), b = Int.random(in: 1 ... .max)
        let product = try Number(a) * Number(b)
        #expect(product.text(grouped: false) == (Decimal(a) * Decimal(b)).description)
        let quotient = try (Number(a) / Number(b)).rounded(to: 34), other = try #require(Decimal(string: (Decimal(a) / Decimal(b)).description, locale: locale))
        #expect(abs(quotient.double / NSDecimalNumber(decimal: other).doubleValue - 1) < 1e-14)
    }
}

@Test(arguments: [
    ("1234567.5", "1,234,567.5"), ("1000", "1,000"), ("999", "999"), ("0.000001", "0.000001"), ("1e-12", "1e-12"), ("1.5e40", "1.5e40"),
    ("1e20", "100,000,000,000,000,000,000"), ("0", "0"), ("12,34,567", "1,234,567"), ("1_000_0", "10,000"), ("5.", "5"), (".5", "0.5"), ("007", "7"),
])
func numbersAreWritten(text: String, expected: String) { #expect(n(text).text() == expected) }

@Test func roundingNeverTouchesTheWholePart() throws {
    #expect(try (n("1") / n("3")).text() == "0.333333333333333")
    #expect(try (n("1") / n("3") * n("3")).text() == "1")
    #expect(try (n("1e20") / n("3")).text() == "33,333,333,333,333,333,333")
    #expect(try (n("2") / n("3")).text(places: 4) == "0.6667")
}

@Test func powersAndRoots() throws {
    #expect(try n("2").raised(to: n("100")).text(grouped: false) == "1267650600228229401496703205376")
    #expect(try n("2").raised(to: n("-2")) == n("0.25"))
    #expect(try n("144").squareRoot() == n("12"))
    #expect(try n("0.0001").squareRoot().text() == "0.01")
    #expect(try n("2").squareRoot().text(places: 30) == "1.41421356237309504880168872421")
    #expect(try n("27").raised(to: n("1") / n("3")).text() == "3")
    #expect(throws: Number.tooLarge) { try n("9").raised(to: n("387420489")) }
    #expect(throws: Number.tooLarge) { try n("0.1").raised(to: n("-400")) }
    #expect(throws: Number.tooSmall) { try n("10").raised(to: n("-400")) }
    #expect(throws: Number.divisionByZero) { try n("0").raised(to: n("-1")) }
    #expect(throws: InputProblem.self) { try n("-4").squareRoot() }
    #expect(throws: InputProblem.self) { try n("-4").raised(to: n("0.3")) }
    #expect(try n("-1").raised(to: n("1e30")) == n("1"))
}
