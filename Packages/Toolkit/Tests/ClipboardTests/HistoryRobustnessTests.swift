import AppKit
import Core
import Foundation
import Testing
@testable import Clipboard

@MainActor @Suite(.serialized) struct HistoryRobustnessTests {
    /// The switch to a different app uses the only examination for late markers.
    @Test func aLateMarkerCountsAfterAnAppSwitch() async {
        let rig = await Rig()
        rig.board.put("hunter2")
        rig.history.frontAppChanged(to: Rig.vault)
        await rig.history.settle()
        rig.history.check()
        #expect(rig.history.items.count == 1)
        // The marker comes between this check and the next one.
        rig.board.types.append("org.nspasteboard.ConcealedType")
        rig.history.check()
        await rig.history.settle()
        #expect(rig.history.items.isEmpty)
        #expect(rig.store.current == .none)
    }

    private nonisolated func record(bytes: Int, copied: Double) -> (UUID, Data) {
        var item = ClipboardItem(kind: .text, byteCount: bytes, digest: UUID().uuidString, copiedAt: Date(timeIntervalSinceReferenceDate: copied))
        item.text = "x"
        struct Saved: Encodable { var version = 1; var item: ClipboardItem }
        return (item.id, try! JSONEncoder().encode(Saved(item: item)))
    }

    @Test func aDamagedSizeDoesNotStopTheApp() async {
        await #expect(processExitsWith: .success) {
            let settings = HistorySettings()
            let now = Date.now
            let items = [10, Int.max].map { ClipboardItem(kind: .text, byteCount: $0, digest: "\($0)", copiedAt: now) }
            _ = HistoryRules.expired(items, settings: settings, now: now)
            exit(0)
        }
    }

    /// The same from real files: does the app read such a file without a complaint?
    @Test func aDamagedSizeIsFoundWhenTheHistoryLoads() async throws {
        let folder = temporaryFolder(), items = folder.appending(path: "items")
        try FileManager.default.createDirectory(at: items, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        for size in [10, Int.max, -5] {
            let (id, data) = record(bytes: size, copied: Double(size == 10 ? 2 : 1))
            try data.write(to: items.appending(path: "\(id.uuidString).json"))
        }
        let loaded = try await HistoryFiles(folder: folder).load()
        #expect(loaded.items.map(\.byteCount) == [10])
    }

    @Test func hostileFiles() async throws {
        let folder = temporaryFolder(), items = folder.appending(path: "items")
        try FileManager.default.createDirectory(at: items, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let outside = folder.appending(path: "outside.txt")
        try Data("mine".utf8).write(to: outside)
        for data in [Data(), Data("{".utf8), Data(count: 5_000_000), Data("{\"version\":1}".utf8), Data([0xFF, 0xFE]),
                              Data((String(repeating: "[", count: 100_000)).utf8)] {
            try data.write(to: items.appending(path: "\(UUID().uuidString).json"))
        }
        try FileManager.default.createSymbolicLink(at: items.appending(path: "\(UUID().uuidString).json"), withDestinationURL: outside)
        try FileManager.default.createDirectory(at: items.appending(path: "\(UUID().uuidString).json"), withIntermediateDirectories: true)
        let history = ClipboardHistory(files: HistoryFiles(folder: folder), store: ClipboardStore(), board: FakeBoard())
        await history.load()
        #expect(history.isLoaded && history.items.isEmpty)
        #expect(try String(contentsOf: outside, encoding: .utf8) == "mine")
    }

    @Test func readOnlyFolder() async throws {
        let rig = await Rig()
        await rig.copy("first")
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: rig.items.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: rig.items.path) }
        await rig.copy("second")
        try await Task.sleep(for: .milliseconds(200))
        #expect(rig.texts == ["first"])
        #expect(rig.history.problem != nil)
        // Deletion that the disk refuses.
        let id = try #require(rig.history.items.first?.id)
        rig.history.delete(id)
        await rig.history.settle()
        try await Task.sleep(for: .milliseconds(200))
        let isOnDisk = rig.fileNames.contains { $0.hasPrefix(id.uuidString) }
        #expect(!isOnDisk || rig.history.problem?.contains("delete") == true || !rig.history.items.isEmpty,
                "The item is gone from the list but stays on the disk, with no message")
    }

    @Test func rapidCopiesAndClears() async {
        let rig = await Rig()
        for step in 0..<1500 {
            rig.clock.advance(0.01)
            rig.board.put("text \(step % 300)")
            rig.history.check()
            if step % 97 == 0 { rig.history.clear(includingPinned: false) }
            if step % 13 == 0 { await Task.yield() }
        }
        await rig.history.settle()
        #expect(rig.history.items.count <= 200)
        #expect(Set(rig.history.items.map(\.digest)).count == rig.history.items.count)
        #expect(Set(rig.fileNames) == Set(rig.history.items.map { "\($0.id.uuidString).json" }))
        let before = rig.texts
        await rig.relaunch()
        #expect(rig.texts == before)
    }

    @Test func aChangeDuringTheReadIsNotSaved() async {
        let rig = await Rig()
        rig.board.put("one")
        rig.board.whileReading = { $0.whileReading = { _ in }; $0.put("two") }
        rig.history.check()
        await rig.history.settle()
        #expect(rig.texts.isEmpty)
        rig.history.check()
        await rig.history.settle()
        #expect(rig.texts == ["two"])
    }

    /// FileDropArea and the home view read with Core, and the history reads with SystemBoard.
    @Test func bothReadersAgree() {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        board.clearContents()
        board.setString("https://example.com", forType: .URL)
        let store = ClipboardStore()
        Pasteboard.refresh(store, from: board)
        guard case .content(.text(let text), _) = SystemBoard(board: board).read() else { Issue.record("no text"); return }
        #expect(store.current == .text(text))
    }
}
