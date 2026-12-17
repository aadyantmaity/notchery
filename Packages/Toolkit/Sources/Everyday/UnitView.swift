import Core
import SwiftUI

/// The contents of the converter. Units in the text have priority over the selected units.
struct Conversion: Equatable, Sendable {
    var text: String
    var from = Unit.named("mi")
    /// Nil until the user selects a unit. Before that, the input sets it.
    var to: Unit?

    struct Reading: Equatable, Sendable { let amount: Number, from: Unit, to: Unit }

    func reading() throws(InputProblem) -> Reading {
        let query = try UnitQuery(text)
        var from = query.from ?? self.from
        if query.from == nil, let to = query.to, to.dimension != from.dimension { from = .named(to.counterpart) }
        return Reading(amount: query.amount, from: from, to: query.to ?? target(for: from))
    }

    private func target(for from: Unit) -> Unit {
        if let to, to.dimension == from.dimension, to != from { return to }
        return .named(from.counterpart)
    }

    /// The units for the menus, also when the text is not readable.
    var shown: (from: Unit, to: Unit) { (try? reading()).map { ($0.from, $0.to) } ?? (from, target(for: from)) }

    func result() throws(InputProblem) -> (reading: Reading, value: Number) {
        let reading = try reading()
        let value = try reading.from.convert(reading.amount, to: reading.to)
        // Some exact results have thirty digits after the point. These digits are not useful.
        return (reading, value.digitCount > 15 && !value.isWhole ? value.rounded(to: max(10, min(value.order, 38))) : value)
    }

    /// When the user selects a unit, this removes the units from the text. Thus the text and the selection always
    /// agree.
    mutating func choose(from newFrom: Unit? = nil, to newTo: Unit? = nil) {
        let now = shown
        if let reading = try? reading() { text = reading.amount.text(grouped: false) }
        from = newFrom ?? now.from
        to = newTo ?? now.to
        // If the user selects the unit of the other side, the two units change places.
        if from == to { if newFrom != nil { to = now.from } else { from = now.to } }
    }

    mutating func swap() {
        let now = shown
        choose(from: now.to, to: now.from)
    }

    mutating func choose(_ dimension: Dimension) {
        guard dimension != shown.from.dimension else { return }
        let first = Self.firstUnits[dimension].map(Unit.named) ?? dimension.units[0]
        choose(from: first, to: Unit.named(first.counterpart))
    }

    private static let firstUnits: [Dimension: String] = [
        .length: "mi", .mass: "kg", .volume: "l", .area: "m²", .speed: "km/h", .time: "h", .data: "GB", .dataRate: "Mbit/s",
        .energy: "kWh", .power: "kW", .pressure: "bar", .fuel: "US mpg",
    ]
}

struct UnitView: View {
    @ViewState var conversion: Conversion

    init(input: String) { _conversion = ViewState(initialValue: Conversion(text: input)) }

    var body: some View {
        let shown = conversion.shown
        let result = Result { () throws(InputProblem) in try conversion.result() }
        ToolPage("Unit converter") {
            LineField("Amount and units", prompt: "5 mi in km", text: $conversion.text)
            UnitMenus(conversion: $conversion)
            if case .success(let (reading, value)) = result {
                AnswerText("\(reading.amount.text(places: 10)) \(reading.from.symbol) = \(value.text(places: 10)) \(reading.to.symbol)")
            }
        } controls: {
            Self.kinds(Binding { shown.from.dimension } set: { conversion.choose($0) })
        } footer: {
            switch result {
            case .success(let (reading, value)):
                StatusLine(Self.note(reading, value))
                CopyButton(text: value.text(places: 10, grouped: false))
            case .failure(let problem): ProblemLine(problem: problem)
            }
        }
    }

    static func kinds(_ dimension: Binding<Dimension>) -> some View {
        MenuChoice("Kind of unit", selection: dimension, options: Dimension.allCases.map { ($0, $0.title) }).fixedSize()
    }

    nonisolated static func note(_ reading: Conversion.Reading, _ value: Number) -> String {
        [reading.from.note ?? reading.to.note, value.isExact ? nil : "Rounded."].compactMap { $0 }.joined(separator: " ")
    }
}

/// One menu is above the other, because long names such as "Imperial tablespoons" are too wide for one line.
struct UnitMenus: View {
    @Binding var conversion: Conversion

    var body: some View {
        let shown = conversion.shown
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 6) {
                menu("From", shown.from) { conversion.choose(from: $0) }
                menu("To", shown.to) { conversion.choose(to: $0) }
            }
            Spacer(minLength: 0)
            Button { conversion.swap() } label: { Image(systemName: "arrow.up.arrow.down") }
                .buttonStyle(.notchSecondary)
                .accessibilityLabel("Swap units")
                .help("Swap units")
        }
        .padding(.leading, 6)
    }

    private func menu(_ label: String, _ unit: Unit, choose: @escaping (Unit) -> Void) -> some View {
        HStack(spacing: 6) {
            Text(label).font(Style.caption).foregroundStyle(Style.textSecondary).frame(width: 30, alignment: .leading).accessibilityHidden(true)
            MenuChoice(label, selection: Binding { unit } set: { choose($0) }, options: unit.dimension.units.map { ($0, $0.name.capitalizedFirst) })
                .fixedSize()
        }
    }
}
