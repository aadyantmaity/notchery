import AppKit
import Foundation
import Testing
@testable import Core

@Suite struct FileJobTests {
    private func original() throws -> URL {
        let url = try temporaryPaths().support.appending(path: "Photo.jpg")
        try Data("original".utf8).write(to: url)
        return url
    }

    @Test func neverReplacesAFile() async throws {
        let file = try original()
        let context = FileJobContext()
        var made: [URL] = []
        for text in ["one", "two"] {
            made.append(try await context.write(nextTo: file) { try Data(text.utf8).write(to: $0) })
        }
        #expect(made.map(\.lastPathComponent) == ["Photo 2.jpg", "Photo 3.jpg"])
        #expect(try String(contentsOf: file, encoding: .utf8) == "original")
        #expect(try String(contentsOf: made[0], encoding: .utf8) == "one")
    }

    @Test func suffixAndExtension() async throws {
        let made = try await FileJobContext().write(nextTo: original(), suffix: "small", extension: "png") { try Data().write(to: $0) }
        #expect(made.lastPathComponent == "Photo small.png")
    }

    @Test func failureLeavesNothingBehind() async throws {
        let file = try original()
        await #expect(throws: Problem.self) {
            try await FileJobContext().write(nextTo: file, suffix: "x") { url in
                try Data("half".utf8).write(to: url)
                throw CocoaError(.fileWriteOutOfSpace)
            }
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: file.deletingLastPathComponent().path) == ["Photo.jpg"])
    }

    @MainActor private func wait(for job: FileJob) async throws {
        for _ in 0..<200 where job.isRunning { try await Task.sleep(for: .milliseconds(10)) }
    }

    @Test @MainActor func reportsSuccessAndFailure() async throws {
        let job = FileJob()
        let url = URL(filePath: "/tmp/a")
        job.run { $0.report(0.5); return [url] }
        #expect(job.isRunning)
        try await wait(for: job)
        #expect(job.state == .finished([url]))
        job.run { _ in throw CocoaError(.fileWriteOutOfSpace) }
        try await wait(for: job)
        guard case .failed = job.state else { Issue.record("expected a failure"); return }
    }

    @Test @MainActor func cancels() async throws {
        let job = FileJob()
        job.run { _ in try await Task.sleep(for: .seconds(30)); return [] }
        job.cancel()
        try await wait(for: job)
        #expect(job.state == .cancelled)
    }
}

@MainActor @Suite(.serialized) struct FileJobLifeTests {
    /// The user goes back to the tools. Nobody can see the result or stop the work.
    @Test func workStopsWhenItsToolGoesAway() async throws {
        let (ends, ended) = AsyncStream.makeStream(of: Bool.self)
        var job: FileJob? = FileJob()
        job?.run { _ in
            do { try await Task.sleep(for: .seconds(30)) } catch { ended.yield(Task.isCancelled); throw error }
            return []
        }
        // Other tests also run jobs. Thus this looks only for its own job.
        let id = ObjectIdentifier(try #require(job))
        #expect(FileJob.active.contains(id))
        try await Task.sleep(for: .milliseconds(50))
        job = nil
        var first: Bool?
        for await end in ends { first = end; break }
        #expect(first == true && !FileJob.active.contains(id))
    }

    @Test func aFinishedJobIsNotRunning() async throws {
        let job = FileJob()
        job.run { _ in [] }
        for _ in 0..<200 where job.isRunning { try await Task.sleep(for: .milliseconds(10)) }
        #expect(!FileJob.active.contains(ObjectIdentifier(job)))
    }
}

@MainActor @Suite(.serialized) struct PasteboardTests {
    /// A private pasteboard. Thus tests never change the clipboard of the user.
    private let board = NSPasteboard(name: .init("notch-test-\(UUID().uuidString)"))

    @Test func readsTextAndFiles() {
        Pasteboard.copy("hello", to: board)
        #expect(Pasteboard.read(board) == .text("hello"))
        board.clearContents()
        board.writeObjects([URL(filePath: "/tmp/a.png") as NSURL])
        #expect(Pasteboard.read(board).files.map(\.path) == ["/tmp/a.png"])
    }

    @Test func skipsSecrets() {
        Pasteboard.copy("hunter2", concealed: true, to: board)
        #expect(board.string(forType: .string) == "hunter2")
        #expect(Pasteboard.read(board) == .none)
        board.clearContents()
        board.setString("hunter2", forType: .string)
        board.setString("", forType: .init("com.agilebits.onepassword"))
        #expect(Pasteboard.read(board) == .none)
    }

    private let png = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==")!

    /// A screenshot has no file, thus the app makes one.
    @Test func aCopiedImageBecomesAFile() throws {
        let store = ClipboardStore()
        board.clearContents()
        board.setData(png, forType: .png)
        Pasteboard.refresh(store, from: board)
        let file = try #require(store.current.files.first)
        defer { try? FileManager.default.removeItem(at: file) }
        #expect(file.pathExtension == "png" && PastedImage.contains(file))
        #expect(try Data(contentsOf: file) == png)
        #expect(try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int == 0o600)
        #expect(PastedImage.outputFolder(for: file) == .downloadsDirectory)
        Pasteboard.refresh(store, from: board, force: true)
        #expect(store.current.files == [file])
    }

    @Test func textAndSecretsDoNotBecomeImages() {
        let store = ClipboardStore()
        board.clearContents()
        board.setString("cells", forType: .string)
        board.setData(png, forType: .png)
        Pasteboard.refresh(store, from: board)
        #expect(store.current == .text("cells"))
        board.clearContents()
        board.setData(png, forType: .png)
        board.setString("", forType: Pasteboard.concealed)
        Pasteboard.refresh(store, from: board)
        #expect(store.current == .none)
    }

    @Test func onlyUsefulFilesCanBePasted() {
        let photo = URL(filePath: "/tmp/a.png"), document = URL(filePath: "/tmp/b.pdf")
        let input = ToolInput.files([photo, document])
        #expect(FileDropArea.pasteable(input, types: [.pdf], current: []) == [document])
        #expect(FileDropArea.pasteable(input, types: [.image], current: [photo]).isEmpty)
        #expect(FileDropArea.pasteable(.text("a.png"), types: [], current: []).isEmpty)
        #expect(PastedImage.outputFolder(for: photo).path == "/tmp")
    }

    @Test func theNewestAreaGetsThePaste() {
        let targets = PasteTargets(), first = UUID(), second = UUID()
        var got: [String] = []
        #expect(!targets.paste([]))
        targets.add(first) { _ in got.append("first"); return true }
        targets.add(second) { _ in got.append("second"); return true }
        #expect(targets.paste([]))
        targets.remove(second)
        #expect(targets.paste([]))
        #expect(got == ["second", "first"])
    }
}

@MainActor @Suite struct StoreTests {
    @Test func highestPriorityActivityWins() {
        let store = NotchStore()
        store.show(NotchActivity(id: "a", icon: .spinner, text: "1", label: "A"))
        store.show(NotchActivity(id: "rec", icon: .symbol("record.circle"), tint: .red, text: "0:42", label: "Recording", priority: 100))
        #expect(store.topActivity?.id == "rec")
        store.hide(id: "rec")
        #expect(store.topActivity?.id == "a")
        store.hide(id: "a")
        #expect(store.topActivity == nil)
    }

}

@Suite struct TextLayoutTests {
    @Test func countsLines() {
        #expect(TextBox.lineCount("", maxLines: 9) == 1)
        #expect(TextBox.lineCount("a\nb\r\nc", maxLines: 9) == 3)
        #expect(TextBox.lineCount(String(repeating: "x", count: 101), maxLines: 9) == 3)
        #expect(TextBox.lineCount(String(repeating: "\n", count: 1_000_000), maxLines: 9) == 9)
    }

    @Test func longTextIsCutForDisplay() throws {
        #expect(TextBox.shortened("short") == nil)
        let start = try #require(TextBox.shortened(String(repeating: "é", count: 5_000_000)))
        #expect(start.utf8.count <= TextBox.maximumShown + 3)
        #expect(start.hasPrefix("éé"))
    }

    @Test @MainActor func windowsLineEndingsAreSplit() {
        #expect(MarkedLines.visible("a\r\nb\nc", around: 2).map(\.text) == ["a", "b", "c"])
    }

    @Test @MainActor func showsOnlyLinesAroundTheProblem() {
        let text = (1...1000).map(String.init).joined(separator: "\n")
        let lines = MarkedLines.visible(text, around: 500, reach: 2)
        #expect(lines.map(\.id) == [498, 499, 500, 501, 502])
        #expect(lines.map(\.text) == ["498", "499", "500", "501", "502"])
        #expect(MarkedLines.visible("a\nb", around: nil).map(\.text) == ["a", "b"])
    }
}
