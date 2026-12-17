import Accessibility
import Core
import SwiftUI

struct ChanceView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ViewState var kind = Chance.Kind.coin
    @ViewState private var count = 1
    @ViewState private var sides = 6
    @ViewState var result: Chance.Throw?
    @ViewState private var turns = 0.0

    private var action: String { kind == .coin ? "Flip" : "Roll" }

    var body: some View {
        ToolPage("Coin and dice") {
            Self.options(kind: kind, count: $count, sides: $sides)
            if let result {
                tiles(result)
                AnswerText(result.summary)
            }
        } controls: {
            Self.kinds($kind)
        } footer: {
            StatusLine(result == nil ? "Every side is equally likely" : "")
            if let result { CopyButton(text: Self.copied(result), primary: false) }
            Button(result == nil ? action : "\(action) again", action: roll).buttonStyle(.notchPrimary).keyboardShortcut(.defaultAction)
        }
        // An old result would not agree with the new selection.
        .onChange(of: kind) { result = nil }
        .onChange(of: count) { result = nil }
        .onChange(of: sides) { result = nil }
    }

    static func kinds(_ kind: Binding<Chance.Kind>) -> some View {
        SegmentedChoice("Coin or dice", selection: kind, options: [(.coin, "Coin"), (.dice, "Dice")])
    }

    static func options(kind: Chance.Kind, count: Binding<Int>, sides: Binding<Int>) -> some View {
        let isOne = count.wrappedValue == 1
        return HStack(spacing: 10) {
            Stepper("\(count.wrappedValue)", value: count, in: Chance.counts)
                .font(Style.body).foregroundStyle(Style.textPrimary).monospacedDigit()
                .accessibilityLabel(kind == .coin ? "How many coins" : "How many dice")
                .accessibilityValue("\(count.wrappedValue)")
            Text(kind == .coin ? (isOne ? "coin" : "coins") : (isOne ? "die" : "dice"))
                .font(Style.body).foregroundStyle(Style.textSecondary).accessibilityHidden(true)
            if kind == .dice {
                MenuChoice("Sides", selection: sides, options: Chance.sides.map { ($0, "\($0) sides") }).fixedSize()
            }
        }
        .padding(.leading, 6)
    }

    private func roll() {
        let new = Chance.roll(kind, count: count, sides: sides)
        withAnimation(reduceMotion ? nil : .snappy(duration: 0.35)) {
            result = new
            if !reduceMotion { turns += 1 }
        }
        AccessibilityNotification.Announcement(new.summary).post()
    }

    private func tiles(_ result: Chance.Throw) -> some View {
        let perRow = 8
        return VStack(alignment: .leading, spacing: 5) {
            ForEach(Array(stride(from: 0, to: result.values.count, by: perRow)), id: \.self) { start in
                HStack(spacing: 5) {
                    ForEach(start..<min(start + perRow, result.values.count), id: \.self) { index in
                        Text(Self.face(result, index))
                            .font(Style.headline)
                            .monospacedDigit()
                            .foregroundStyle(Style.textPrimary)
                            .frame(width: 32, height: 32)
                            .background(Style.fillControl, in: .rect(cornerRadius: result.kind == .coin ? 16 : 7))
                            .rotation3DEffect(.degrees(turns * 360), axis: (x: 1, y: 0, z: 0))
                    }
                }
            }
        }
        .padding(.leading, 6)
        .accessibilityElement()
        .accessibilityLabel(Self.copied(result))
    }

    nonisolated static func face(_ result: Chance.Throw, _ index: Int) -> String {
        result.kind == .coin ? (result.values[index] == 1 ? "H" : "T") : String(result.values[index])
    }

    /// "Heads", "Heads, tails, heads" or "3 + 5 = 8".
    nonisolated static func copied(_ result: Chance.Throw) -> String {
        switch result.kind {
        case .coin: result.values.map { $0 == 1 ? "heads" : "tails" }.joined(separator: ", ").capitalizedFirst
        case .dice: result.values.count == 1 ? "\(result.total)" : result.values.map(String.init).joined(separator: " + ") + " = \(result.total)"
        }
    }
}
