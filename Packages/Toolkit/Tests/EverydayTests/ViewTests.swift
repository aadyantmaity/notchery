import AppKit
import Core
import SwiftUI
import Testing
@testable import Everyday

/// The width that the panel gives to the content of a tool.
private let panel: CGFloat = 336

/// The size of a view when it gets the width of the panel. If it is wider, the panel cuts it.
@MainActor private func size(_ view: some View) -> CGSize {
    NSHostingController(rootView: view).sizeThatFits(in: CGSize(width: panel, height: 100_000))
}

/// The width that a view needs to show all content on one line.
@MainActor private func fullWidth(_ view: some View) -> CGFloat { NSHostingView(rootView: view.fixedSize()).fittingSize.width }

@MainActor @Test func everyToolFitsThePanel() throws {
    let texts = [
        "", "12 * (3 + 4)", "2^126", "-1234567890123456789 * 1234567890123456789", "12 * oops " + String(repeating: "+ 1 ", count: 60), "abcdefghijklmnopqrstuvwxyzabcdefghijklmnopqrstuvwxyz",
        "$5 + €5", "1,5 + 1", "字字字字字字字字字字字字字字字字字字字字字字字字字字字字字字", "5 mi in km", "5 imperial tablespoons in cubic centimeters", "5 mi in kilograms", "12345678901234567890 light years in nanometers",
        "5 abcdefghijklmnopqrstuvwxyzabcdefghijkl in km", "2004-02-29", "2024-01-15 to 2024-03-01", "9999-12-31", String(repeating: "wide ", count: 400), String(repeating: "W", count: 2000),
    ]
    for tool in EverydayModule.tools {
        for text in texts {
            let size = size(tool.makeView(text.isEmpty ? .none : .text(text)))
            #expect(size.width <= panel && size.height > 60 && size.height < 420, "\(tool.id) \(text.prefix(20)): \(size)")
        }
    }
}

@MainActor @Test func everyStateFitsThePanel() throws {
    var views: [(String, AnyView)] = []
    for text in ["2004-02-29", "1600-01-01", "9999-12-31", ""] { views.append(("age \(text)", AnyView(DaysView(input: text, mode: .age)))) }
    views.append(("long ago", AnyView(DaysView(input: "1600-01-01 to 9999-12-31"))))
    for count in [1, 20] {
        let coins = Chance.Throw(kind: .coin, sides: 2, values: Array(repeating: 2, count: count)), dice = Chance.Throw(kind: .dice, sides: 100, values: Array(repeating: 100, count: count))
        views += [("coins", AnyView(ChanceView(result: coins))), ("dice", AnyView(ChanceView(kind: .dice, result: dice)))]
    }
    for (name, view) in views {
        let size = size(view)
        #expect(size.width <= panel && size.height > 60 && size.height < 420, "\(name): \(size)")
    }
}

/// A title or a menu becomes shorter when there is no space. Thus a cut title does not show as a page that is too
/// wide.
@MainActor @Test func titlesAndMenusAreNotCutOff() {
    func header(_ title: String, _ controls: some View) -> CGFloat { fullWidth(ToolPage(title) { EmptyView() } controls: { controls }) }
    for dimension in Dimension.allCases {
        #expect(header("Unit converter", UnitView.kinds(.constant(dimension))) <= panel, "\(dimension)")
        for unit in dimension.units {
            let width = fullWidth(UnitMenus(conversion: .constant(Conversion(text: "5", from: unit, to: .named(unit.counterpart)))))
            #expect(width <= panel, "\(unit.name) \(width)")
        }
    }
    #expect(header("Days and age", DaysView.modes(.constant(.between))) <= panel)
    #expect(header("Coin and dice", ChanceView.kinds(.constant(.dice))) <= panel)
    #expect(fullWidth(ChanceView.options(kind: .dice, count: .constant(20), sides: .constant(100))) <= panel)
    #expect(fullWidth(DaysView.fields(.constant(Day(9999, 12, 30)!), .constant(Day(9999, 12, 30)!), mode: .age)) <= panel)
    #expect(fullWidth(DaysView.leapChoice(.constant(.march1))) <= panel)
}

/// Long text uses more lines, and the view does not cut it.
@MainActor @Test func longResultsWrap() {
    let number = String(repeating: "123,", count: 60)
    let line = size(AnswerText("1")).height
    #expect(size(AnswerText(number)).height >= line * (fullWidth(AnswerText(number)) / panel).rounded(.up))
    #expect(size(FactRow(label: "Characters", value: "10,000,000, or 8,000,000 without spaces, and more")).height > size(FactRow(label: "Characters", value: "1")).height)
    #expect(size(ProblemLine(problem: InputProblem(String(repeating: "long words ", count: 20)))).height > size(ProblemLine(problem: InputProblem("x"))).height)
}

@MainActor @Test func hugeTextDoesNotFreezeTheApp() {
    let text = String(repeating: "The quick brown fox. ", count: 500_000)
    let time = ContinuousClock().measure { _ = size(WordCountView(text: text)) }
    #expect(time < .seconds(4), "\(time)")
}

@MainActor @Test func theWordCountAppears() async throws {
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: panel, height: 600), styleMask: .borderless, backing: .buffered, defer: true)
    window.isReleasedWhenClosed = false
    let host = NSHostingView(rootView: WordCountView(text: "Some words here").fixedSize(horizontal: false, vertical: true))
    window.contentView = host
    host.layoutSubtreeIfNeeded()
    let before = host.fittingSize.height
    for _ in 0..<100 where host.fittingSize.height <= before {
        try await Task.sleep(for: .milliseconds(50))
        host.layoutSubtreeIfNeeded()
    }
    #expect(host.fittingSize.height > before)
}
