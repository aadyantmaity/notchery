import AppKit
import Carbon.HIToolbox
import Core
import SwiftUI
import Testing
@testable import Notchery

private let screen = NotchGeometry(
    screen: CGRect(x: 0, y: 0, width: 1470, height: 956), safeTop: 32,
    leftArea: CGRect(x: 0, y: 924, width: 643, height: 32), rightArea: CGRect(x: 828, y: 924, width: 642, height: 32),
    menuBarHeight: 33)

private func wait(_ milliseconds: Int) async throws { try await Task.sleep(for: .milliseconds(milliseconds)) }

/// What a tool with a job does, as the test sees it.
@MainActor private final class Watch {
    weak var job: FileJob?
    var made = 0
    nonisolated(unsafe) var result = "none"
    var duration = 60_000
}

private struct JobView: View {
    let watch: Watch
    @ViewState private var job = FileJob()
    var body: some View {
        ToolPage("Job") { FileJobStatus(job, title: "Working") }
            .onAppear {
                guard !job.isRunning else { return }
                watch.job = job
                watch.made += 1
                let (watch, duration) = (watch, watch.duration)
                job.run { _ in
                    do { try await Task.sleep(for: .milliseconds(duration)) } catch { watch.result = "cancelled"; throw error }
                    watch.result = "finished"
                    return []
                }
            }
    }
}

@MainActor private final class Desk {
    let watch = Watch()
    let model: NotchModel
    let controller: NotchController
    var tool: Tool { model.registry.tool(id: "job")! }

    init() throws {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.accessory)
        let watch = watch
        let tools = SampleModule.tools + [Tool(id: "job", name: "Job", summary: "", symbol: "gear", category: .images) { _ in AnyView(JobView(watch: watch)) }]
        let paths = ToolkitPaths(support: FileManager.default.temporaryDirectory.appending(path: "notch-job-\(UUID().uuidString)"))
        model = NotchModel(geometry: screen, registry: ToolRegistry(tools: tools), context: ToolkitContext(paths: paths))
        let defaults = try #require(UserDefaults(suiteName: "notch-job-\(UUID().uuidString)"))
        controller = NotchController(model: model, preferences: Preferences(defaults: defaults), makeMenu: { nil },
                                     pointer: { CGPoint(x: 100, y: 100) }, pressedButtons: { 0 }, board: .withUniqueName())
    }

    func start() async throws {
        controller.open(fromKeyboard: true)
        model.open(tool)
        for _ in 0..<200 where watch.job?.isRunning != true { try await wait(10) }
        #expect(FileJob.isAnyRunning)
    }
    func stopped() async throws -> Bool {
        for _ in 0..<200 where FileJob.isAnyRunning { try await wait(10) }
        return !FileJob.isAnyRunning
    }
}

@MainActor @Suite(.serialized) struct JobLifetimeTests {
    @Test func backStopsTheJobAndReleasesIt() async throws {
        let desk = try Desk(); defer { desk.controller.invalidate() }
        try await desk.start()
        desk.model.goHome()
        #expect(try await desk.stopped())
        try await wait(100)
        #expect(desk.watch.result == "cancelled" && desk.watch.job == nil)
    }

    /// The app releases the controller of a display that the user disconnects.
    @Test func aRemovedDisplayLeavesNoJobBehind() async throws {
        var desk: Desk? = try Desk()
        try await desk!.start()
        desk!.controller.invalidate()
        desk = nil
        for _ in 0..<200 where FileJob.isAnyRunning { try await wait(10) }
        #expect(!FileJob.isAnyRunning)
    }

    @Test func theToolStaysWhileItsJobRuns() async throws {
        let desk = try Desk(); defer { desk.controller.invalidate() }
        desk.watch.duration = 1500
        desk.controller.keepContent = .milliseconds(200)
        try await desk.start()
        desk.controller.close()
        try await wait(900)
        #expect(desk.model.isShowing(desk.tool) && desk.watch.result == "none")
        try await wait(1200)
        #expect(desk.watch.result == "finished")
        #expect(!desk.model.isShowing(desk.tool), "the tool goes away later")
    }

    /// The result must stay as long as after a job that ends while the panel is open.
    @Test func theResultStaysForTheFullTime() async throws {
        let desk = try Desk(); defer { desk.controller.invalidate() }
        desk.watch.duration = 1800
        desk.controller.keepContent = .milliseconds(2000)
        try await desk.start()
        desk.controller.close()
        for _ in 0..<300 where desk.watch.result == "none" { try await wait(10) }
        #expect(desk.watch.result == "finished")
        try await wait(800)
        #expect(desk.model.isShowing(desk.tool), "the result went away less than 0.8 s after the job ended, and the limit is 2 s")
    }

    /// A voice recording runs, and the user looks at the progress of a different tool.
    @Test func openingThePanelDuringARecordingKeepsTheJob() async throws {
        let desk = try Desk(); defer { desk.controller.invalidate() }
        desk.model.context.notch.show(NotchActivity(id: "rec", icon: .symbol("record.circle"), text: "0:01", label: "Recording", priority: 100, toolID: SampleModule.toolID))
        try await desk.start()
        desk.controller.close()
        try await wait(300)
        #expect(desk.watch.result == "none")
        desk.controller.open(fromKeyboard: false)
        try await wait(800)
        #expect(desk.watch.result == "none", "the job was \(desk.watch.result)")
        #expect(desk.model.isShowing(desk.tool))
    }

    /// Files that the user drops on the panel start at the home view, thus the job stops.
    @Test func aDropStopsTheJob() async throws {
        let desk = try Desk(); defer { desk.controller.invalidate() }
        try await desk.start()
        desk.controller.container.onFiles([URL(filePath: "/tmp/nope.png")])
        try await wait(800)
        #expect(desk.watch.result == "cancelled" && !FileJob.isAnyRunning)
    }

    @Test func manyOpenCloseRoundsDoNotLeak() async throws {
        let desk = try Desk(); defer { desk.controller.invalidate() }
        for round in 0..<40 {
            try await desk.start()
            if round % 2 == 0 { desk.model.open(desk.tool) } else { desk.controller.close(); desk.model.goHome() }
            try await wait(20)
        }
        desk.model.goHome()
        #expect(try await desk.stopped())
        #expect(desk.watch.made >= 40)
    }

    // MARK: Settings

    @Test func settingsCloseAndOpenAgain() async throws {
        _ = NSApplication.shared
        final class Token {}
        weak var last: Token?
        var made = 0, ticks = 0
        struct Probe: View {
            let token: Token; let tick: () -> Void
            var body: some View { Text("x").frame(width: 200, height: 100).task { while !Task.isCancelled { tick(); try? await Task.sleep(for: .milliseconds(20)) } } }
        }
        let settings = SettingsWindow { made += 1; let token = Token(); last = token; return AnyView(Probe(token: token) { ticks += 1 }) }
        for round in 1...5 {
            settings.show(); settings.show()
            #expect(made == round)
            let window = try #require(NSApp.windows.first { $0.title == "Notchery Settings" && $0.isVisible })
            try await wait(200)
            #expect(window.frame.width >= 200)
            window.performClose(nil)
            try await wait(300)
            let before = ticks
            try await wait(200)
            #expect(ticks == before && !window.isVisible, "still polls \(ticks - before)")
            #expect(last == nil, "view stays")
        }
    }

    @Test func closingSettingsStopsTheShortcutRecorder() async throws {
        _ = NSApplication.shared
        let defaults = try #require(UserDefaults(suiteName: "notch-tests"))
        defaults.removePersistentDomain(forName: "notch-tests")
        let preferences = Preferences(defaults: defaults)
        let settings = SettingsWindow { AnyView(SettingsView(preferences: preferences, sections: [], permissions: PermissionSetup([]),
                                                             loginItem: LoginItem(.init(status: { .notRegistered }, register: {}, unregister: {})))) }
        func show() async throws -> NSWindow {
            settings.show()
            try await wait(400)
            return try #require(NSApp.windows.first { $0.title == "Notchery Settings" && $0.isVisible })
        }
        // These events stay in this process and do not go through the system.
        func click(_ window: NSWindow, _ place: CGPoint) async throws {
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                window.sendEvent(try #require(NSEvent.mouseEvent(with: type, location: place, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)))
            }
            try await wait(20)
        }
        func key(_ code: UInt16) throws {
            NSApp.sendEvent(try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.control, .option, .command], timestamp: 0, windowNumber: 0, context: nil,
                                                          characters: "k", charactersIgnoringModifiers: "k", isARepeat: false, keyCode: code)))
        }
        let window = try await show()
        let start = preferences.shortcut
        var place: CGPoint?
        search: for x in [440.0, 425, 410] {
            for y in stride(from: 20, to: window.frame.height - 30, by: 9) {
                try await click(window, CGPoint(x: x, y: y))
                try key(40)
                if preferences.shortcut != start { place = CGPoint(x: x, y: y); break search }
            }
        }
        let button = try #require(place, "the test found no button of the shortcut recorder")
        window.performClose(nil)
        try await wait(200)
        let again = try await show()
        try await click(again, button)
        try await wait(100)
        again.performClose(nil)
        try await wait(300)
        let before = preferences.shortcut
        try key(38)
        try await wait(100)
        #expect(preferences.shortcut == before, "the recorder still reads keys after the window closed")
    }

    // MARK: Hot keys

    @Test func exclusiveKeysAreReleased() async throws {
        let rare = Shortcut(keyCode: UInt32(kVK_F19), modifiers: [.control, .option, .command, .shift])
        for _ in 0..<50 {
            var key: HotKey? = HotKey(rare, isExclusive: true) {}
            #expect(key != nil)
            #expect(HotKey(rare, isExclusive: true) {} == nil)
            #expect(HotKey(rare) {} == nil)
            key = nil
        }
        #expect(HotKey(rare) {} != nil)
    }

    // MARK: Search results

    @Test func searchResultsAreNeverOld() throws {
        let tools = Modules.all.flatMap { $0.tools }
        let registry = ToolRegistry(tools: tools)
        let model = NotchModel(geometry: screen, registry: registry, context: ToolkitContext(paths: ToolkitPaths(support: .temporaryDirectory)))
        var g = SystemRandomNumberGenerator()
        let parts = ["p", "d", "f", " ", "i", "m", "é", "e\u{301}", "JSON", "csv", "\n"]
        for step in 0..<20_000 {
            switch Int.random(in: 0..<10, using: &g) {
            case 0: model.goHome()
            case 1: model.query = ""
            case 2: if !model.query.isEmpty { model.query.removeLast() }
            case 3: model.open(.category(.pdfs))
            case 4: model.isSearchFocused.toggle()
            case 5: model.moveSelection(by: 1)
            default: model.query = (0..<Int.random(in: 0...4, using: &g)).map { _ in parts.randomElement(using: &g)! }.joined()
            }
            let expected = model.query.contains { !$0.isWhitespace } ? registry.search(model.query).map(\.id) : []
            if model.results.map(\.id) != expected { Issue.record("step \(step) \(model.query.debugDescription)"); return }
            if let selection = model.selection, case .home = model.route, !model.items.isEmpty, !model.items.indices.contains(selection) { Issue.record("selection \(selection) of \(model.items.count) step \(step) \(model.query.debugDescription)"); return }
        }
    }
}
