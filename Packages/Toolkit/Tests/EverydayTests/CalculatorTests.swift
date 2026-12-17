import Core
import Foundation
import Testing
@testable import Everyday

private func text(_ expression: String) -> String {
    do { return try Calculator.answer(expression).text(grouped: false) } catch { return "error: \(error.message)" }
}
private func problem(_ expression: String) -> InputProblem? {
    do { _ = try Calculator.answer(expression); return nil } catch { return error }
}

@Test(arguments: [
    ("12 * (3 + 4)", "84"), ("0.1 + 0.2", "0.3"), ("1.1 * 3", "3.3"), ("2 + 3 * 4", "14"), ("10 - 4 - 3", "3"), ("100 / 10 / 5", "2"),
    ("2^3^2", "512"), ("-2^2", "-4"), ("(-2)^2", "4"), ("2^-2", "0.25"), ("2 ** 10", "1024"), ("2 * -3", "-6"), ("--5", "5"), ("5 - -3", "8"), ("-2 * 3", "-6"),
    ("2^-2 * 4", "1"), ("-(3 + 4)", "-7"), ("+5", "5"), ("1,234,567 + 1", "1234568"), ("1,234.5*2", "2469"), ("3 × 4 ÷ 2", "6"), ("7 − 2", "5"), ("3x4", "12"), ("3 x 4", "12"),
    ("2(3+4)", "14"), ("(1+1)(2+2)", "8"), ("sqrt(16) + 2", "6"), ("sqrt 16^2", "16"), ("√9", "3"), ("1e3 + 1", "1001"), ("5 + 5 =", "10"), ("what is 2 + 2?", "4"),
    ("2pi", "6.28318530717959"), ("[1 + 2] * 3", "9"), ("10 / 4", "2.5"), ("1/3*3", "1"), ("$80 + $5", "85"), (".5 + .5", "1"), ("20 plus 5 times 2", "30"),
    // Percentages
    ("15% of 80", "12"), ("15 % of $80", "12"), ("15 percent of 80", "12"), ("what is 15% of 80?", "12"), ("80 + 15%", "92"), ("80 - 15%", "68"), ("80 * 15%", "12"), ("80 / 50%", "160"),
    ("100 + 10% + 10%", "121"), ("80 + 15% * 2", "80.3"), ("80 + (15%)", "92"), ("10% + 5%", "0.15"), ("80 + (10% + 5%)", "92"), ("15% off 80", "68"), ("15% off 80 + 20", "88"), ("15%", "0.15"), ("-15%", "-0.15"),
    ("80 + -15%", "68"), ("(10 + 5)% of 80", "12"), ("10 + 15% of 80", "22"), ("1/4 of 80", "20"), ("15% of 80 + 10%", "13.2"), ("7.25% of 19.99", "1.449275"),
    ("what percent of 80 is 12", "15%"), ("What % of 80 is 12?", "15%"), ("12 is what percent of 80", "15%"), ("what percent is 12 of 80", "15%"), ("12 as a percentage of 80", "15%"),
    ("what percent of (40 + 40) is 2 * 6", "15%"), ("12 is 15% of what", "80"), ("15% of what is 12?", "80"), ("percent change from 80 to 100", "25%"), ("what is the percent change from 100 to 80", "-20%"),
])
func answers(expression: String, expected: String) { #expect(text(expression) == expected) }

@Test func percentOfTheLeftIsExplained() throws {
    #expect(try Calculator.answer("80 + 15%").tookPercentOfLeft)
    #expect(try !Calculator.answer("15% of 80").tookPercentOfLeft)
    #expect(CalculatorView.note(try Calculator.answer("10 / 3")) == "Rounded.")
    #expect(CalculatorView.note(try Calculator.answer("10 / 4")) == "")
}

/// Each message tells the position of the problem.
@Test(arguments: [
    ("12 * * 3", "A number is missing between “*” and “*”.", "* *"),
    ("* 3", "A number is missing before “*”.", "*"),
    ("2 3", "Something is missing before “3”, such as + or *.", "3"),
    ("10 % 3", "Say what to do with the percentage, as in 15% of 80.", "3"),
    ("(1 + 2))", "This closing parenthesis has no opening one.", ")"),
    ("3 * ()", "There is nothing inside these parentheses.", "()"),
    ("10 / (5 - 5)", "Dividing by zero has no answer.", "(5 - 5)"),
    ("1 + 10 / 0", "Dividing by zero has no answer.", "0"),
    ("0^-1", "Dividing by zero has no answer.", "^"),
    ("3 + apples", "“apples” is not a number or a sign.", "apples"),
    ("2x + 3", "“x” is not a number or a sign.", "x"),
    ("3 & 4", "“&” does not belong in a calculation.", "&"),
    ("1.2.3 + 1", "This has two decimal points.", "1.2.3"),
    ("1,5 + 1", "Commas go between thousands, as in 1,234. For decimals, use a point, as in 1.5.", "1,5"),
    ("1.234,56", "Use a point for decimals and commas for thousands, as in 1,234.56.", "1.234,56"),
    ("0x1F", "Only ordinary decimal numbers work here.", "0x1F"),
    ("1 = 1", "“=” can only be at the end.", "="),
    ("$5 + €5", "These are different currencies, and this does not know the exchange rate.", "€"),
    ("5 off 80", "“off” needs a percentage before it, as in 15% off 80.", "5"),
    ("sqrt(-4)", "A negative number has no square root.", "(-4)"),
    ("what percent of 0 is 5", "Nothing can be a percentage of zero.", "0"),
    ("9^9^9", Number.tooLarge.message, "^"),
    ("5%%", "One percent sign is enough.", "%"),
])
func errorsSayWhere(expression: String, message: String, place: String) throws {
    let found = try #require(problem(expression))
    #expect(found.message == message)
    let range = try #require(found.range)
    #expect(String(Array(expression)[range]) == place)
    #expect(!found.isUnfinished)
}

@Test(arguments: ["", "  ", "12 *", "12 * (3 + 4", "(", "-", "15% of", "sqrt"])
func halfTypedIsNotAnError(expression: String) { #expect(problem(expression)?.isUnfinished == true, "\(String(describing: problem(expression)))") }

/// Background threads have a stack of 512 KB.
@Test func deepNestingDoesNotCrash() async {
    let results = await withCheckedContinuation { continuation in
        let thread = Thread {
            let depth = 4_900
            continuation.resume(returning: [
                text(String(repeating: "(", count: depth) + "7" + String(repeating: ")", count: depth)),
                text(String(repeating: "-", count: depth) + "7"),
                text(String(repeating: "2^", count: depth) + "0"),
                text(String(repeating: "(", count: depth)),
                text(String(repeating: "√", count: 3_000) + "1"),
                text(String(repeating: "(", count: 1_000_000)),
            ])
        }
        thread.stackSize = 512 << 10
        thread.start()
    }
    #expect(results[0] == "7")
    #expect(results[1] == "7")
    #expect(results[2].hasPrefix("error"))
    #expect(results[3].hasPrefix("error"))
    #expect(results[4] == "1")
    #expect(results[5].hasPrefix("error: That is too long"))
}

/// The user can type all possible text. This test only makes sure that there is no crash, and that error positions
/// are in the text.
@Test func nonsenseNeverCrashes() {
    let pieces = ["1", "0", "9999999999", ".", ",", "%", "(", ")", "^", "-", "+", "*", "/", " ", "of", "off", "what", "is", "percent", "e", "e99", "x", "√", "=", "?", "$", "🙂", "to", "as a", "\r\n"]
    for _ in 0..<40_000 {
        let expression = (0..<Int.random(in: 1...9)).map { _ in pieces.randomElement()! }.joined(separator: Bool.random() ? " " : "")
        if let range = problem(expression)?.range {
            #expect(range.lowerBound >= 0 && range.upperBound <= expression.count, "\(expression)")
            _ = Excerpt(expression, around: range)
        }
    }
}

@Test func excerptsAreShort() {
    let text = String(repeating: "1 + ", count: 100) + "oops" + String(repeating: " + 1", count: 100)
    let excerpt = Excerpt(text, around: 400..<404)
    #expect(excerpt.marked == "oops")
    #expect(excerpt.before.hasPrefix("…") && excerpt.after.hasSuffix("…"))
    #expect((excerpt.before + excerpt.marked + excerpt.after).count < 50)
    #expect(Excerpt("1 + x", around: 4..<5) == Excerpt("1 + x", around: 4..<9))
}
