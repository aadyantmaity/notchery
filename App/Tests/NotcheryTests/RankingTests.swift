import AppKit
import Core
import SwiftUI
import Testing
@testable import Notchery

/// The final checks that use all modules together.
@Suite struct RankingTests {
    private let registry = ToolRegistry(tools: Modules.all.flatMap { $0.tools })

    private func top(_ text: String) -> String? { registry.suggestions(for: .text(text)).first?.name }

    @Test(arguments: [
        (#"{"job": "sync", "status": "queued", "retries": 2}"#, "JSON"),
        ("SELECT id, name FROM users WHERE active = 1 ORDER BY name", "SQL"),
        ("15% of 80", "Calculator"), ("12 * (3 + 4)", "Calculator"), ("5 mi in km", "Unit"),
        ("name: notch\nversion: 2\nitems:\n  - one\n  - two", "YAML"),
    ]) func rightToolComesFirst(_ text: String, _ expected: String) {
        let name = top(text)
        #expect(name?.localizedCaseInsensitiveContains(expected) == true, "got \(name ?? "nothing")")
    }

    @Test(arguments: [
        "Hey, are we still on for lunch tomorrow?", "Note: buy milk", "Please select a seat from the list.",
        "password", "Thanks! I'll update the doc and create a new one.", "The quick brown fox jumps over the lazy dog.",
        "Homework 3 is due Friday at 5.", "hello", "(206) 555-0142", "2026-12-16", "1.2.3", "42", "10-12", "/usr/local/bin",
        "Meet at 5 in the lobby", "24/7", "i = i + 1;",
    ]) func ordinaryTextSuggestsNothingOdd(_ text: String) {
        #expect(registry.suggestions(for: .text(text)).map(\.name) == [])
    }

    @Test func toolCount() {
        let counts = Dictionary(uniqueKeysWithValues: Modules.all.map { (String(describing: $0), $0.tools.count) })
        print("TOOLS", counts.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value)" })
        #expect(registry.tools.count == counts.values.reduce(0, +), "two tools share an id")
    }

    /// The app does not include the tools for these texts. The other tools must not give incorrect suggestions.
    @Test(arguments: [
        "eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJzdWIiOiIxMjM0NTY3ODkwIiwibmFtZSI6IkpvaG4gRG9lIiwiaWF0IjoxNTE2MjM5MDIyfQ.SflKxwRJSMeKKF2QT4fwpMeJf36POk6yJV_adQssw5c",
        "SGVsbG8sIHdvcmxkISBUaGlzIGlzIGEgdGVzdC4=",
        "1765843200",
        "#0A6FE8",
    ]) func encodedTextSuggestsNothingOdd(_ text: String) {
        #expect(registry.suggestions(for: .text(text)).map(\.name) == [])
    }

    @Test func theExampleToolIsNotInTheApp() {
        #expect(registry.tool(id: SampleModule.toolID) == nil)
    }

    @Test func categoriesMakeFullRows() {
        let all = ToolCategory.allCases
        #expect(CategoryGrid.rows(all).map(\.count) == [3, 3])
        #expect(CategoryGrid.rows(Array((all + all).prefix(7))).map(\.count) == [4, 3])
        #expect(CategoryGrid.rows(Array((all + all).prefix(8))).map(\.count) == [4, 4])
        #expect(CategoryGrid.rows([]).isEmpty)
    }

    /// If a tool is wider than the panel, the panel cuts its edges.
    @Test @MainActor func everyToolFitsThePanel() {
        let folder = FileManager.default.temporaryDirectory.appending(path: "notch-fit-\(UUID().uuidString)", directoryHint: .isDirectory)
        let paths = ToolkitPaths(support: folder)
        let context = ToolkitContext(paths: paths)
        let width = NotchGeometry.openWidth - 24
        // Makes sure that the measurement finds a view that is too wide.
        let wide = HStack { Button("A button that is far too long to fit") {}.buttonStyle(.notchPrimary); SegmentedChoice("x", selection: .constant("a long choice"), options: ["a long choice", "another choice"].map { ($0, $0) }) }
        #expect(NSHostingController(rootView: wide).sizeThatFits(in: CGSize(width: width, height: 260)).width > width)
        for tool in registry.tools {
            let view = tool.makeView(.none).environment(context).environment(\.colorScheme, .dark)
            let needed = NSHostingController(rootView: view).sizeThatFits(in: CGSize(width: width, height: 260)).width
            #expect(needed <= width + 0.5, "\(tool.name) needs \(needed)")
        }
    }

    @Test(arguments: [
        (["/tmp/a.heic"], "Convert"), (["/tmp/a.pdf", "/tmp/b.pdf"], "Merge PDF"), (["/tmp/a.mov"], "Video converter"),
    ]) func rightToolComesFirstForFiles(_ paths: [String], _ expected: String) {
        let name = registry.suggestions(for: .files(paths.map { URL(filePath: $0) })).first?.name
        #expect(name?.localizedCaseInsensitiveContains(expected) == true, "got \(name ?? "nothing")")
    }

    @MainActor @Test func clipboardOpensStraightToHistoryAndOthersList() throws {
        let model = try makeModel(tools: registry.tools)
        model.open(.category(.clipboard))
        guard case .tool(let tool, _) = model.route else { Issue.record("no tool opened"); return }
        #expect(tool.category == .clipboard)
        model.goHome()
        model.open(.category(.everyday))
        guard case .category(.everyday) = model.route else { Issue.record("no list opened"); return }
    }

    /// A real panel and a private clipboard. The test gives Command-V directly to the panel.
    @MainActor @Test func pasteGoesToTheOpenToolOrTheHomeView() async throws {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.accessory)
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let model = try makeModel(tools: registry.tools)
        let defaults = try #require(UserDefaults(suiteName: "notch-tests"))
        let controller = NotchController(model: model, preferences: Preferences(defaults: defaults), makeMenu: { nil },
                                         pointer: { CGPoint(x: 100, y: 100) }, pressedButtons: { 0 }, board: board)
        defer { controller.invalidate() }
        func pasteKey() throws -> Bool {
            controller.panel.performKeyEquivalent(with: try #require(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0, windowNumber: controller.panel.windowNumber,
                context: nil, characters: "v", charactersIgnoringModifiers: "v", isARepeat: false, keyCode: 9)))
        }
        func copy(_ path: String) {
            board.clearContents()
            board.writeObjects([URL(filePath: path) as NSURL])
        }
        controller.open(fromKeyboard: true)
        copy("/tmp/notch-missing-a.pdf")
        #expect(try pasteKey())
        #expect(model.input.files.map(\.lastPathComponent) == ["notch-missing-a.pdf"])
        for _ in 0..<300 where model.suggestions.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        #expect(model.inputLabel == nil, "no file name adjacent to the notch")
        #expect(model.isInputGiven)

        let merge = try #require(registry.tools.first { $0.name == "Merge PDF" })
        model.open(merge, input: ToolInput.none)
        try await Task.sleep(for: .milliseconds(300))
        #expect(try pasteKey())
        copy("/tmp/notch-missing-a.png")
        #expect(try !pasteKey(), "a picture is not a PDF")

        let calculator = try #require(registry.tools.first { $0.name.hasPrefix("Calculator") })
        model.open(calculator, input: ToolInput.none)
        try await Task.sleep(for: .milliseconds(300))
        #expect(try !pasteKey(), "this tool has no file area")

        // A screenshot. The panel finds it without a key, because it looks for new copies while it is open.
        model.goHome()
        let image = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 4, pixelsHigh: 4, bitsPerSample: 8, samplesPerPixel: 4,
                                     hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
        board.clearContents()
        board.setData(try #require(image?.representation(using: .png, properties: [:])), forType: .png)
        for _ in 0..<300 where model.inputLabel != "Image" || model.suggestions.first?.category != .images { try await Task.sleep(for: .milliseconds(10)) }
        let file = try #require(model.input.files.first)
        defer { try? FileManager.default.removeItem(at: file) }
        #expect(model.inputLabel == "Image")
        #expect(model.suggestions.first?.category == .images)
    }

    /// The space adjacent to the notch is small. A cut label is not readable.
    @Test func labelsFitAdjacentToTheNotch() {
        // The notch of a 13-inch MacBook Air.
        let space = (NotchGeometry.openWidth - 185) / 2 - 24
        for label in Set(registry.tools.map { $0.inputLabel ?? "Text" }) {
            let width = (label as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 11, weight: .semibold)]).width
            #expect(width < space, "\(label) needs \(width) of \(space)")
        }
    }

    @Test func listsEveryTool() {
        for category in ToolCategory.allCases { print("LIST", category.name, registry.tools(in: category).map(\.name)) }
        #expect(registry.tools.count == 30)
    }
}
