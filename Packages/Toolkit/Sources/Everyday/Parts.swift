import Core
import SwiftUI

/// The answer, in large text that is easy to find.
struct AnswerText: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text)
            .font(Style.headline)
            .foregroundStyle(Style.textPrimary)
            .textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.leading, 6)
    }
}

/// A name and a value.
struct FactRow: View {
    static let labelWidth: CGFloat = 92
    let label: String
    let value: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(label).font(Style.caption).foregroundStyle(Style.textSecondary).frame(width: Self.labelWidth, alignment: .leading)
            Text(value).font(Style.body).foregroundStyle(Style.textPrimary).textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.leading, 6)
        .frame(minHeight: 18)
        .accessibilityElement(children: .combine)
    }
}

/// A `InputProblem` in a footer. Incomplete input does not show as an error.
struct ProblemLine: View {
    let problem: InputProblem
    var body: some View { StatusLine(problem.message, problem.isUnfinished ? .plain : .failed) }
}

struct MenuChoice<Value: Hashable>: View {
    let label: String
    @Binding var selection: Value
    let options: [(value: Value, title: String)]

    init(_ label: String, selection: Binding<Value>, options: [(value: Value, title: String)]) {
        self.label = label
        _selection = selection
        self.options = options
    }

    var body: some View {
        Picker(label, selection: $selection) {
            ForEach(options, id: \.value) { Text($0.title).tag($0.value) }
        }
        .pickerStyle(.menu)
        .labelsHidden()
        .accessibilityLabel(label)
    }
}
