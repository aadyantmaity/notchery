import Core
import Foundation
import ImageIO
import Testing
@testable import Clipboard

@MainActor @Suite struct FilesTests {
    @Test func everythingSurvivesARelaunch() async throws {
        let rig = await Rig()
        let long = String(repeating: "Long línes 👩‍👩‍👧 of text\n", count: 3_000) + "needle"
        await rig.copy(long)
        await rig.copy("short")
        rig.history.togglePin(rig.history.items[0].id)
        rig.history.change { $0.maximumCount = 500; $0.maximumDays = nil }
        let before = rig.history.items
        await rig.relaunch()
        #expect(rig.history.items == before)
        #expect(rig.history.settings.maximumCount == 500 && rig.history.settings.maximumDays == nil)
        #expect(rig.history.items[1].text.count == ClipboardItem.headLength)
        #expect(await rig.history.files.fullText(rig.history.items[1]) == long)
        #expect(await rig.history.copy(rig.history.items[1].id))
        #expect(rig.board.written == [.text(long)])
    }

    @Test func onlyThePersonCanReadIt() async throws {
        let rig = await Rig()
        await rig.copy(String(repeating: "long ", count: 2_000))
        rig.history.change { $0.maximumCount = 50 }
        await rig.history.settle()
        func mode(_ url: URL) throws -> Int {
            try #require(FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int)
        }
        #expect(try mode(rig.folder) == 0o700)
        #expect(try mode(rig.items) == 0o700)
        #expect(try mode(rig.folder.appending(path: "settings.json")) == 0o600)
        #expect(rig.fileNames.count == 2)
        for name in rig.fileNames { #expect(try mode(rig.items.appending(path: name)) == 0o600) }
    }

    @Test func damagedFilesLoseOnlyThemselves() async throws {
        let rig = await Rig()
        for text in ["a", "b", "c"] { await rig.copy(text) }
        await rig.copy(String(repeating: "long ", count: 2_000))
        let items = rig.history.items
        // An incomplete file, a file with incorrect data, and a long text without its end.
        try Data("{\"version\":1,\"item\":{".utf8).write(to: rig.items.appending(path: "\(items[1].id).json"))
        try Data([0xFF, 0x00, 0x12]).write(to: rig.items.appending(path: "\(items[2].id).json"))
        try Data("lon".utf8).write(to: rig.items.appending(path: "\(items[0].id).payload"))
        // A file from a crash.
        try Data("x".utf8).write(to: rig.items.appending(path: ".half.json.ABC"))
        try Data("x".utf8).write(to: rig.items.appending(path: "\(UUID()).payload"))
        await rig.relaunch()
        #expect(rig.texts == ["a"])
        #expect(rig.history.problem == "3 saved items were damaged and have been removed.")
        #expect(rig.fileNames == ["\(items[3].id).json"])
    }

    @Test func itemsFromANewerVersionAreLeftAlone() async throws {
        let rig = await Rig()
        let id = UUID()
        try Data(#"{"version":99,"item":{"new":true}}"#.utf8).write(to: rig.items.appending(path: "\(id).json"))
        try Data("x".utf8).write(to: rig.items.appending(path: "\(id).payload"))
        await rig.relaunch()
        #expect(rig.texts.isEmpty && rig.history.problem == nil)
        #expect(rig.fileNames.count == 2)
    }

    @Test func damagedSettingsPauseInsteadOfForgettingExclusions() async throws {
        let rig = await Rig()
        rig.history.exclude(Rig.vault)
        await rig.history.settle()
        try Data("{".utf8).write(to: rig.folder.appending(path: "settings.json"))
        await rig.relaunch()
        #expect(rig.history.settings.isPaused && rig.history.problem != nil)
        await rig.copy("one")
        #expect(rig.texts.isEmpty)
    }

    @Test func aFolderThatCannotBeMadeIsReported() async throws {
        let blocked = temporaryFolder()
        try Data().write(to: blocked)
        defer { try? FileManager.default.removeItem(at: blocked) }
        let board = FakeBoard()
        let history = ClipboardHistory(files: HistoryFiles(folder: blocked), store: ClipboardStore(), board: board)
        await history.load()
        #expect(!history.isLoaded && history.problem != nil)
        board.put("one")
        history.check()
        #expect(board.reads == 0)
    }

    /// The app saves nothing until the user turns the history on. Then it stays on.
    @Test func theHistoryCanStartOff() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "notch-off-\(UUID().uuidString)"), board = FakeBoard()
        defer { try? FileManager.default.removeItem(at: folder) }
        let files = HistoryFiles(folder: folder, startsPaused: true)
        let history = ClipboardHistory(files: files, store: ClipboardStore(), board: board)
        await history.load()
        #expect(history.isOff)
        board.put("one")
        history.check()
        #expect(board.reads == 0)
        history.change { $0.isPaused = false }
        #expect(!history.isOff)
        files.flush()
        #expect(try await !HistoryFiles(folder: folder, startsPaused: true).load().settings.isPaused)
    }

    /// An update from a version where the history started on.
    @Test func theHistoryOfAnEarlierVersionStaysOn() async throws {
        let rig = await Rig()
        await rig.copy("one")
        await rig.history.settle()
        let folder = rig.items.deletingLastPathComponent(), settings = folder.appending(path: "settings.json")
        try? FileManager.default.removeItem(at: settings)
        let first = try await HistoryFiles(folder: folder, startsPaused: true).load()
        #expect(first.items.count == 1 && !first.settings.isPaused)
        for file in try FileManager.default.contentsOfDirectory(at: rig.items, includingPropertiesForKeys: nil) { try FileManager.default.removeItem(at: file) }
        let cleared = try await HistoryFiles(folder: folder, startsPaused: true).load()
        #expect(cleared.items.isEmpty && !cleared.settings.isPaused)
    }

    @Test func aFullDiskIsReportedAndTheItemDropped() async throws {
        let rig = await Rig()
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: rig.items.path)
        await rig.copy("one")
        for _ in 0..<100 where !rig.texts.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        #expect(rig.texts.isEmpty && rig.history.problem?.hasPrefix("The last copy could not be saved.") == true)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: rig.items.path)
    }

    @Test func searchReachesTheEndOfLongText() async {
        let rig = await Rig()
        await rig.copy(String(repeating: "hay ", count: 5_000) + "needle")
        await rig.copy("nothing here")
        let long = rig.history.items[1].id
        #expect(await rig.history.files.search(rig.history.items, for: "NEEDLE hay") == [long])
        #expect(await rig.history.files.search(rig.history.items, for: "needle soup") == [])
        #expect(await rig.history.files.search(rig.history.items, for: "notes").count == 2)
    }

    @Test func tiffIsKeptAsPNGWithAThumbnail() async throws {
        let rig = await Rig()
        let tiff = testImage(width: 300, height: 200, type: .tiff)
        rig.board.put(.image(tiff, type: "public.tiff"), types: ["public.tiff"])
        rig.history.check()
        await rig.history.settle()
        let item = try #require(rig.history.items.first)
        #expect(item.imageType == "public.png" && item.pixelWidth == 300 && item.pixelHeight == 200)
        let data = try #require(await rig.history.files.payload(item))
        #expect(data.starts(with: [0x89, 0x50, 0x4E, 0x47]) && data.count == item.byteCount)
        #expect(await rig.history.files.image(item)?.width == 96)
        #expect(await rig.history.files.image(item, maximumPixels: 150)?.width == 150)
        // The same picture again is the same item.
        rig.board.put(.image(tiff, type: "public.tiff"), types: ["public.tiff"])
        rig.history.check()
        await rig.history.settle()
        #expect(rig.history.items.count == 1)
        await rig.relaunch()
        #expect(rig.history.items == [item])
    }

    @Test func badAndLargeImagesAreRefused() {
        func prepare(_ data: Data) -> HistoryFiles.PrepareError? {
            let capture = Capture(content: .image(data, type: "public.png"), types: [], date: .now)
            if case .failure(let error) = HistoryFiles.prepare(capture) { return error }
            return nil
        }
        #expect(prepare(Data("not an image".utf8)) == .unreadableImage)
        let large = testImage(width: 2_700, height: 2_700)
        #expect(large.count > HistoryRules.maximumImageBytes)
        #expect(prepare(large) == .tooLarge(bytes: large.count, limit: HistoryRules.maximumImageBytes))
    }

    @Test func aFullHistoryLoadsQuickly() async {
        let rig = await Rig()
        rig.history.change { $0.maximumCount = 1_000 }
        for number in 0..<1_000 {
            let capture = Capture(content: .text("item \(number)"), types: [], date: rig.clock.now)
            if case .success(let prepared) = HistoryFiles.prepare(capture) { rig.history.files.save(prepared) { Issue.record("\($0)") } }
        }
        await rig.history.settle()
        let time = await ContinuousClock().measure { await rig.relaunch() }
        #expect(rig.history.items.count == 1_000)
        #expect(time < .seconds(12))
    }
}
