import AppKit
import Core
import ServiceManagement
import SwiftUI
import Testing
@testable import Clipboard
@testable import Notchery

/// These tests use simulated permissions. They never show a question from macOS.
@MainActor @Suite struct PermissionTests {
    @MainActor private final class Fake {
        var states: [String: Permission.State] = [:]
        var answers: [String: Permission.State] = [:]
        var asked: [String] = []
        var pages = 0
        var isAsking = false

        func permission(_ id: String, needsReopening: Bool = false) -> Permission {
            Permission(id: id, name: id, purpose: "For \(id).", page: "Page", needsReopening: needsReopening, state: { self.states[id] ?? .notAsked }) {
                #expect(!self.isAsking, "two questions at the same time")
                self.isAsking = true
                await Task.yield()
                self.isAsking = false
                self.asked.append(id)
                self.states[id] = self.answers[id] ?? .off
            }
        }
        func setup(_ permissions: [Permission]) -> PermissionSetup { PermissionSetup(permissions) { _ in self.pages += 1 } }
    }

    @Test func oneClickAsksForAllThatAreMissing() async {
        let fake = Fake()
        fake.states["a"] = .on
        fake.answers = ["b": .on, "c": .on]
        let setup = fake.setup(["a", "b", "c"].map { fake.permission($0) })
        await setup.setUpAll()
        #expect(fake.asked == ["b", "c"])
        #expect(setup.isComplete && setup.phase == .idle && fake.pages == 0 && !setup.needsReopening)
    }

    @Test func waitsForSystemSettingsThenContinues() async {
        let fake = Fake()
        fake.answers = ["last": .on]
        let setup = fake.setup([fake.permission("screen", needsReopening: true), fake.permission("last")])
        await setup.setUpAll()
        #expect(setup.phase == .inSettings(id: "screen") && fake.pages == 1 && fake.asked == ["screen"])
        await setup.setUpAll()
        #expect(fake.asked == ["screen"], "a second click does nothing")
        await setup.proceed()
        #expect(fake.asked == ["screen", "last"] && setup.phase == .idle)
        #expect(setup.needsReopening && !setup.isComplete)
    }

    @Test func stopEndsTheSetup() async {
        let fake = Fake()
        let setup = fake.setup([fake.permission("a"), fake.permission("b")])
        await setup.setUpAll()
        setup.cancel()
        #expect(setup.phase == .idle && fake.asked == ["a"])
        await setup.proceed()
        #expect(fake.asked == ["a"])
    }

    /// This only reads the list. It does not read a state that shows a question.
    @Test func theAppListsFourPermissions() {
        let all = PermissionSetup.ordered(Modules.all.flatMap { $0.permissions } + [FolderPermission.permission])
        #expect(all.map(\.id) == ["microphone", "folders", "screen", "clipboard"])
        #expect(all.allSatisfy { $0.page != nil })
    }

    @Test func missingFoldersAreNotARefusal() async {
        #expect(await FolderPermission.canRead([FileManager.default.temporaryDirectory, URL(filePath: "/nope/missing")]))
        #expect(await !FolderPermission.canRead([URL(filePath: "/private/var/root")]))
    }

    /// A simulated macOS. The test does not change the login items of this Mac.
    @Test func openAtLogin() {
        struct Refused: Error {}
        var status = SMAppService.Status.notFound, refuses = false
        let item = LoginItem(.init(status: { status }, register: { if refuses { throw Refused() }; status = .enabled },
                                   unregister: { status = .notRegistered }))
        #expect(!item.isOn, "off until the user turns it on")
        item.isOn = true
        #expect(item.isOn && item.problem == nil)
        item.isOn = false
        #expect(!item.isOn)
        refuses = true
        item.isOn = true
        #expect(!item.isOn && item.problem != nil)
        // The user turned it off in System Settings.
        status = .requiresApproval
        item.isOn = true
        #expect(item.isOn && item.needsApproval && item.problem == nil)
    }

    /// The settings window must fit on a 13-inch screen.
    @Test func settingsFit() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "notch-settings-\(UUID().uuidString)")
        let history = ClipboardHistory(files: HistoryFiles(folder: folder), store: ClipboardStore(), board: SystemBoard(board: .withUniqueName()))
        await history.load()
        let fake = Fake()
        let setup = fake.setup(["Microphone", "Desktop, Documents and Downloads", "Screen recording", "Clipboard"].map { fake.permission($0) })
        let defaults = try #require(UserDefaults(suiteName: "notch-tests"))
        func height(_ maximum: CGFloat) -> CGFloat {
            let view = SettingsView(
                preferences: Preferences(defaults: defaults),
                sections: [("Clipboard history", AnyView(HistorySettingsView(history: history)))], permissions: setup,
                loginItem: LoginItem(.init(status: { .requiresApproval }, register: {}, unregister: {})), maximumHeight: maximum)
            return NSHostingController(rootView: view).sizeThatFits(in: CGSize(width: 480, height: 5000)).height
        }
        print("SETTINGS height", height(5000))
        #expect(height(5000) > 600 && height(5000) < 1_000)
        #expect(height(600) == 600, "the form must scroll")
    }

    @Test func reopenWaitsForTheEndOfTheApp() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "notch-reopen-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let app = Process()
        app.executableURL = URL(filePath: "/bin/sleep")
        app.arguments = ["1"]
        try app.run()
        let script = Process()
        script.executableURL = URL(filePath: "/bin/sh")
        // `touch` replaces `open`. Thus the test opens no app.
        script.arguments = ["-c", AppReopener.script.replacing("open ", with: "touch "), "sh", "\(app.processIdentifier)", folder.appending(path: "it's open").path]
        try script.run()
        try await Task.sleep(for: .milliseconds(400))
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).isEmpty)
        for _ in 0..<60 where script.isRunning { try await Task.sleep(for: .milliseconds(100)) }
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == ["it's open"])
    }
}
