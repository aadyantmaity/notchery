import Core
import SwiftUI

struct DaysView: View {
    enum Mode: Hashable { case between, age }

    @ViewState private var mode: Mode
    @ViewState private var first: Day
    @ViewState private var second: Day
    @ViewState private var countsBoth = false
    @ViewState private var leapRule = Day.LeapRule.march1

    init(input: String, mode: Mode = .between) {
        _mode = ViewState(initialValue: mode)
        let today = Day.today()
        let pair = Day.pair(input)
        _first = ViewState(initialValue: pair?.0 ?? Day(input) ?? today)
        _second = ViewState(initialValue: pair?.1 ?? today)
    }

    var body: some View {
        ToolPage("Days and age") {
            Self.fields($first, $second, mode: mode)
            switch mode {
            case .between: between
            case .age: age
            }
        } controls: {
            Self.modes($mode)
        } footer: {
            switch mode {
            case .between:
                StatusLine(span.isBackwards ? "The second date is before the first." : "")
                CopyButton(text: String(days))
            case .age:
                switch ageResult {
                case .success(let age):
                    StatusLine(first.isLeapDay ? Self.leapNote(leapRule) : "")
                    CopyButton(text: age.span.text)
                case .failure(let problem): ProblemLine(problem: problem)
                }
            }
        }
    }

    // MARK: Days between

    private var span: Span { Span(from: first, to: second) }
    private var days: Int { span.totalDays + (countsBoth ? 1 : 0) }

    @ViewBuilder private var between: some View {
        AnswerText(counted(days, "day"))
        if days >= 7 { FactRow(label: "In weeks", value: Span.weeks(days)) }
        if span.months + span.years > 0, !countsBoth { FactRow(label: "In months", value: span.text) }
        Toggle("Count both the first and the last day", isOn: $countsBoth)
            .toggleStyle(.checkbox).font(Style.caption).foregroundStyle(Style.textPrimary).padding(.leading, 6)
    }

    // MARK: Age

    private var ageResult: Result<Age, InputProblem> {
        Result { () throws(InputProblem) in try Age(born: first, on: second, leapRule: leapRule) }
    }

    @ViewBuilder private var age: some View {
        if case .success(let age) = ageResult {
            AnswerText(age.span.text)
            FactRow(label: "In days", value: counted(age.span.totalDays, "day"))
            if let next = age.nextBirthday {
                FactRow(label: "Next birthday", value: age.daysToBirthday == 0 ? "That day" : "\(next.text), in \(counted(age.daysToBirthday, "day"))")
            }
        }
        if first.isLeapDay { Self.leapChoice($leapRule) }
    }

    // MARK: Parts

    static func modes(_ mode: Binding<Mode>) -> some View {
        SegmentedChoice("What to work out", selection: mode, options: [(.between, "Days between"), (.age, "Age")])
    }

    static func fields(_ first: Binding<Day>, _ second: Binding<Day>, mode: Mode) -> some View {
        HStack(spacing: 12) {
            DayField(label: mode == .between ? "From" : "Born", day: first)
            DayField(label: mode == .between ? "To" : "Age on", day: second)
        }
        .padding(.leading, 6)
    }

    static func leapChoice(_ rule: Binding<Day.LeapRule>) -> some View {
        HStack(spacing: 8) {
            Text("In other years").font(Style.caption).foregroundStyle(Style.textSecondary).frame(width: FactRow.labelWidth, alignment: .leading)
            SegmentedChoice("Birthday in years without 29 February", selection: rule, options: [(.february28, "28 February"), (.march1, "1 March")])
        }
        .padding(.leading, 6)
    }

    nonisolated static func leapNote(_ rule: Day.LeapRule) -> String {
        switch rule {
        case .march1: "Without a 29 February, a year is complete on 1 March. Many countries count this way."
        case .february28: "Without a 29 February, a year is complete on 28 February."
        }
    }
}

/// A date that the user types or changes in steps.
private struct DayField: View {
    let label: String
    @Binding var day: Day

    private static let range = Day(1600, 1, 1)!.date...Day(9999, 12, 31)!.date

    var body: some View {
        HStack(spacing: 6) {
            Text(label).font(Style.caption).foregroundStyle(Style.textSecondary).accessibilityHidden(true)
            DatePicker(label, selection: Binding { day.date } set: { day = Day($0) }, in: Self.range, displayedComponents: .date)
                .datePickerStyle(.stepperField)
                .labelsHidden()
                .accessibilityLabel(label)
                // This keeps days in Greenwich time, where each day has 24 hours.
                .environment(\.calendar, Day.calendar)
                .environment(\.timeZone, .gmt)
        }
        .fixedSize()
    }
}
