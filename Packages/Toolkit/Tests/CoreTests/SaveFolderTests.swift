import Foundation
import Testing
@testable import Core

@MainActor struct SaveFolderTests {
    private let root = FileManager.default.temporaryDirectory.appending(path: "save-folder-\(UUID().uuidString)").resolvingSymlinksInPath()

    private func folder(_ name: String) throws -> URL {
        let url = root.appending(path: name, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func original() throws -> URL {
        let file = try folder("originals").appending(path: "Photo.txt")
        try Data("original".utf8).write(to: file)
        return file
    }

    private func settings() -> UserDefaults { UserDefaults(suiteName: "notch-test-\(UUID().uuidString)")! }

    private func run(_ job: FileJob, on file: URL) async -> FileJob.State {
        job.run { [try await $0.write(nextTo: file, suffix: "new") { try Data("new".utf8).write(to: $0) }] }
        while job.isRunning { try? await Task.sleep(for: .milliseconds(5)) }
        return job.state
    }

    private func place(_ state: FileJob.State) -> String? {
        if case .finished(let files) = state { files.first?.deletingLastPathComponent().lastPathComponent } else { nil }
    }

    @Test func usesTheOriginalThenTheDefaultThenTheOneTimeFolder() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let file = try original()
        let location = SaveLocation(defaults: settings())
        let job = FileJob(location: location)
        #expect(place(await run(job, on: file)) == "originals")
        location.folder = SavedFolder(try folder("default"))
        #expect(place(await run(job, on: file)) == "default")
        job.folderOnce = SavedFolder(try folder("once"))
        #expect(place(await run(job, on: file)) == "once")
        #expect(job.folderOnce == nil)
        #expect(place(await run(job, on: file)) == "default", "only one time")
        location.folder = nil
        #expect(place(await run(job, on: file)) == "originals")
        #expect(try String(contentsOf: file, encoding: .utf8) == "original")
    }

    @Test func neverReplacesAFileInTheFolder() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let file = try original()
        let location = SaveLocation(defaults: settings())
        location.folder = SavedFolder(try folder("default"))
        for _ in 0..<3 { _ = await run(FileJob(location: location), on: file) }
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.appending(path: "default").path).count == 3)
    }

    @Test func remembersTheFolderAfterARestart() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let defaults = settings()
        let chosen = try folder("default")
        SaveLocation(defaults: defaults).folder = SavedFolder(chosen)
        #expect(try SaveLocation(defaults: defaults).folder?.resolved().resolvingSymlinksInPath().path == chosen.path)
        SaveLocation(defaults: defaults).folder = nil
        #expect(SaveLocation(defaults: defaults).folder == nil)
    }

    @Test func findsARenamedFolder() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let saved = SavedFolder(try folder("before"))
        let after = root.appending(path: "after")
        try FileManager.default.moveItem(at: root.appending(path: "before"), to: after)
        #expect(try saved.resolved().resolvingSymlinksInPath().path == after.path)
    }

    @Test func aMissingFolderIsAnErrorAndNotADifferentFolder() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let file = try original()
        let location = SaveLocation(defaults: settings())
        location.folder = SavedFolder(try folder("gone"))
        try FileManager.default.removeItem(at: root.appending(path: "gone"))
        guard case .failed(let message) = await run(FileJob(location: location), on: file) else { Issue.record("must fail"); return }
        #expect(message.contains("“gone” is not available"))
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.appending(path: "originals").path) == ["Photo.txt"])
    }

    @Test func aFolderInTheTrashIsGone() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let saved = SavedFolder(try folder("thrown"))
        _ = try folder(".Trash")
        try FileManager.default.moveItem(at: root.appending(path: "thrown"), to: root.appending(path: ".Trash/thrown"))
        #expect(throws: (any Error).self) { try saved.resolved() }
    }

    @Test func namesTheFolderOfTheOriginals() {
        let (a, b) = (root.appending(path: "Trip/a.mov"), root.appending(path: "Trip/b.mov"))
        #expect(SaveRow.place(of: [a]) == "in Trip")
        #expect(SaveRow.place(of: [a, b]) == "in Trip")
        #expect(SaveRow.place(of: [a, root.appending(path: "Other/c.mov")]) == "in the folder of each original")
        #expect(SaveRow.place(of: [PastedImage.folder.appending(path: "x.png")]) == "in Downloads")
    }

    @Test func tellsWhereFilesGo() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let (a, b) = (SavedFolder(try folder("A")), SavedFolder(try folder("B")))
        #expect(SaveRow.text(once: nil, location: nil, usual: "in Music") == "Saves in Music")
        #expect(SaveRow.text(once: nil, location: a, usual: "") == "Saves in A")
        #expect(SaveRow.text(once: b, location: a, usual: "") == "Saves in B, this time only")
    }
}
