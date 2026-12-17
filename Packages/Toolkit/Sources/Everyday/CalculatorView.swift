import Core
import SwiftUI

struct CalculatorView: View {
    @ViewState var input: String

    private var result: Result<Calculator.Answer, InputProblem> {
        Result { () throws(InputProblem) in try Calculator.answer(input) }
    }

    var body: some View {
        let result = result
        ToolPage("Calculator") {
            LineField("Calculation", prompt: "12 * (3 + 4) or 15% of 80", text: $input)
            switch result {
            case .success(let answer): AnswerText("= " + answer.text(grouped: true))
            case .failure(let problem):
                if let range = problem.range, !range.isEmpty, !problem.isUnfinished { MarkedExpression(excerpt: .init(input, around: range)) }
            }
        } footer: {
            switch result {
            case .success(let answer):
                StatusLine(Self.note(answer))
                CopyButton(text: answer.text(grouped: false))
            case .failure(let problem): ProblemLine(problem: problem)
            }
        }
    }

    nonisolated static func note(_ answer: Calculator.Answer) -> String {
        [answer.tookPercentOfLeft ? "The percentage is of the amount before it." : nil, answer.value.isExact ? nil : "Rounded."]
            .compactMap { $0 }.joined(separator: " ")
    }
}

/// The part of a text around a problem. It is short enough for approximately one line.
struct Excerpt: Equatable {
    let before: String, marked: String, after: String

    init(_ text: String, around range: Range<Int>, width: Int = 40) {
        let characters = Array(text)
        let range = range.clamped(to: 0..<characters.count)
        let end = min(range.upperBound, range.lowerBound + width / 2)
        let start = max(0, range.lowerBound - width / 2)
        let stop = min(characters.count, max(end, start + width))
        before = (start > 0 ? "…" : "") + String(characters[start..<range.lowerBound])
        marked = String(characters[range.lowerBound..<end])
        after = String(characters[end..<stop]) + (stop < characters.count ? "…" : "")
    }
}

private struct MarkedExpression: View {
    let excerpt: Excerpt

    var body: some View {
        let marked = Text(excerpt.marked).foregroundStyle(Style.textFailed).underline()
        Text("\(Text(excerpt.before))\(marked)\(Text(excerpt.after))")
            .font(Style.code)
            .foregroundStyle(Style.textSecondary)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.leading, 12)
            .accessibilityLabel("Problem at “\(excerpt.marked)”")
    }
}
