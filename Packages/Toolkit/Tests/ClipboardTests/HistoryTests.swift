import Core
import Foundation
import Testing
@testable import Clipboard

@MainActor @Suite struct HistoryTests {
    @Test func recordsWhatIsCopied() async {
        let rig = await Rig()
        await rig.copy("one")
        await rig.copy("https://example.com")
        #expect(rig.texts == ["https://example.com", "one"])
        #expect(rig.history.items.map(\.kind) == [.link, .text])
        #expect(rig.history.items[0].source == Rig.notes)
        #expect(rig.store.current == .text("https://example.com"))
        #expect(rig.store.changeCount == rig.board.changeCount)
    }

    @Test func readsOnlyWhenTheCountChanges() async {
        let rig = await Rig()
        for _ in 0..<20 { rig.history.check() }
        #expect(rig.board.reads == 0)
        await rig.copy("one")
        for _ in 0..<20 { rig.history.check() }
        #expect(rig.board.reads == 1)
    }

    @Test func whatWasThereAtLaunchIsNotRecorded() async {
        let rig = await Rig()
        rig.board.put("copied while the app was closed")
        await rig.relaunch()
        rig.history.check()
        await rig.history.settle()
        #expect(rig.texts.isEmpty && rig.board.reads == 0)
    }

    @Test func sameContentMovesUpInsteadOfRepeating() async {
        let rig = await Rig()
        await rig.copy("one")
        rig.history.togglePin(rig.history.items[0].id)
        await rig.copy("two")
        await rig.copy("one")
        #expect(rig.texts == ["one", "two"])
        #expect(rig.history.items[0].isPinned)
        await rig.relaunch()
        #expect(rig.texts == ["one", "two"])
    }

    @Test func choosingCopiesBackWithoutADuplicate() async {
        let rig = await Rig()
        await rig.copy("one")
        await rig.copy("two")
        let reads = rig.board.reads
        rig.clock.advance(1)
        #expect(await rig.history.copy(rig.history.items[1].id))
        rig.history.check()
        await rig.history.settle()
        #expect(rig.board.written == [.text("one")])
        #expect(rig.texts == ["one", "two"])
        #expect(rig.board.reads == reads)
        #expect(rig.store.current == .text("one"))
        #expect(rig.store.changeCount == rig.board.changeCount)
    }

    @Test func choosingRecordsACopyMadeJustBefore() async {
        let rig = await Rig()
        await rig.copy("one")
        rig.clock.advance(1)
        rig.board.put("just now")
        #expect(await rig.history.copy(rig.history.items[0].id))
        await rig.history.settle()
        #expect(Set(rig.texts) == ["one", "just now"])
    }

    // MARK: Private

    @Test func privateContentIsNeverRecorded() async {
        let rig = await Rig()
        await rig.copy("one")
        rig.board.put(.text("hunter2"), types: ["public.utf8-plain-text", "org.nspasteboard.ConcealedType"])
        rig.history.check()
        await rig.history.settle()
        #expect(rig.texts == ["one"])
        #expect(rig.store.current == .none)
        #expect(rig.store.changeCount == rig.board.changeCount)
    }

    @Test func theAppReadsACopiedImageAgain() async {
        let rig = await Rig()
        rig.board.put(.image(testImage(width: 4, height: 4), type: "public.png"), types: ["public.png"])
        rig.history.check()
        await rig.history.settle()
        #expect(rig.store.changeCount != rig.board.changeCount)
    }

    @Test func markerAddedLateRemovesTheItem() async {
        let rig = await Rig()
        await rig.copy("hunter2")
        #expect(rig.texts == ["hunter2"])
        rig.board.types.append("org.nspasteboard.ConcealedType")
        rig.history.check()
        await rig.history.settle()
        #expect(rig.texts.isEmpty && rig.fileNames.isEmpty)
        #expect(rig.store.current == .none)
        #expect(rig.board.reads == 1)
    }

    @Test func contentThatChangesDuringTheReadIsLeftForTheNextCheck() async {
        let rig = await Rig()
        rig.board.put("first")
        rig.board.whileReading = { $0.whileReading = { _ in }; $0.put("second") }
        rig.history.check()
        await rig.history.settle()
        #expect(rig.texts.isEmpty)
        rig.history.check()
        await rig.history.settle()
        #expect(rig.texts == ["second"])
    }

    // MARK: Excluded apps

    @Test func excludedAppsAreNotEvenRead() async {
        let rig = await Rig()
        rig.history.exclude(Rig.vault)
        rig.history.frontAppChanged(to: Rig.vault)
        await rig.copy("secret")
        // The app leaves and copies a moment later.
        rig.history.frontAppChanged(to: Rig.notes)
        await rig.copy("late secret")
        #expect(rig.texts.isEmpty && rig.board.reads == 0)
        rig.clock.advance(60)
        await rig.copy("fine")
        #expect(rig.texts == ["fine"])
    }

    @Test func copyJustBeforeSwitchingBelongsToTheAppThatLeft() async {
        let rig = await Rig()
        rig.board.put("from notes")
        rig.history.frontAppChanged(to: Rig.vault)
        await rig.history.settle()
        #expect(rig.history.items.first?.source == Rig.notes)
    }

    @Test func itemsFromAnAppExcludedLaterCanBeDeleted() async {
        let rig = await Rig()
        await rig.copy("one")
        await rig.copy("kept")
        rig.history.togglePin(rig.history.items[0].id)
        rig.history.exclude(Rig.notes)
        #expect(rig.history.itemsFromExcludedApps.map(\.text) == ["one"])
        rig.history.deleteItemsFromExcludedApps()
        #expect(rig.texts == ["kept"])
    }

    // MARK: Pause and access

    @Test func pausedRecordsNothingAndResumingSkipsWhatWasMissed() async {
        let rig = await Rig()
        rig.history.change { $0.isPaused = true }
        await rig.copy("missed")
        rig.history.change { $0.isPaused = false }
        rig.history.check()
        await rig.history.settle()
        #expect(rig.texts.isEmpty && rig.board.reads == 0)
        await rig.copy("seen")
        #expect(rig.texts == ["seen"])
    }

    @Test func timerRunsOnlyWhenNotPaused() async {
        let rig = await Rig()
        #expect(!rig.history.isWatching)
        rig.history.startWatching()
        #expect(rig.history.isWatching)
        rig.history.change { $0.isPaused = true }
        #expect(!rig.history.isWatching)
        rig.history.change { $0.isPaused = false }
        #expect(rig.history.isWatching)
        rig.history.stop()
        #expect(!rig.history.isWatching)
    }

    @Test func timerPicksUpACopy() async throws {
        let rig = await Rig()
        rig.history.startWatching()
        rig.board.put("by itself")
        for _ in 0..<100 where rig.texts.isEmpty { try await Task.sleep(for: .milliseconds(50)) }
        #expect(rig.texts == ["by itself"])
        rig.history.stop()
    }

    @Test(arguments: [ClipboardStore.Access.asks, .denied]) func neverReadsByItselfWithoutAccess(access: ClipboardStore.Access) async {
        let rig = await Rig()
        rig.board.access = access
        await rig.copy("one")
        await rig.copy("two")
        #expect(rig.board.reads == 0 && rig.texts.isEmpty)
        #expect(rig.history.access == access && rig.store.access == access)
        rig.board.access = .allowed
        await rig.copy("three")
        #expect(rig.texts == ["three"])
        #expect(rig.store.access == .allowed)
    }

    @Test func buttonSavesOneCopyWhenMacOSAsks() async {
        let rig = await Rig()
        rig.board.access = .asks
        await rig.copy("wanted")
        rig.history.saveCurrentCopy()
        await rig.history.settle()
        #expect(rig.texts == ["wanted"] && rig.board.reads == 1)
        rig.board.put(.text("secret"), types: ["com.agilebits.onepassword"])
        rig.history.saveCurrentCopy()
        await rig.history.settle()
        #expect(rig.texts == ["wanted"] && rig.history.problem != nil)
    }

    @Test func refusalStopsReadingUntilThePersonDecides() async {
        let rig = await Rig()
        rig.board.isUndecided = true
        rig.board.put("one")
        rig.board.result = .refused
        rig.history.check()
        #expect(rig.history.access == .asks && rig.board.reads == 1)
        await rig.copy("two")
        #expect(rig.board.reads == 1)
        rig.board.isUndecided = false
        await rig.copy("three")
        #expect(rig.texts == ["three"])
    }

    // MARK: Limits, pins and clearing

    @Test func limitsApplyWhenCopyingAndWhenChanged() async {
        let rig = await Rig()
        for number in 1...55 { await rig.copy("\(number)") }
        rig.history.togglePin(rig.history.items.last!.id)
        rig.history.change { $0.maximumCount = 50 }
        await rig.history.settle()
        #expect(rig.history.items.count == 51 && rig.texts.last == "1")
        #expect(rig.fileNames.count == 51)
        await rig.copy("new")
        #expect(rig.history.items.count == 51 && rig.texts.first == "new")
    }

    @Test func oldItemsGoWithoutAnythingNewBeingCopied() async {
        let rig = await Rig()
        await rig.copy("one")
        rig.clock.advance(31 * 86_400)
        rig.history.removeExpired()
        await rig.history.settle()
        #expect(rig.texts.isEmpty && rig.fileNames.isEmpty)
    }

    @Test func clearKeepsPinsUnlessAsked() async {
        let rig = await Rig()
        await rig.copy("pinned")
        rig.history.togglePin(rig.history.items[0].id)
        await rig.copy("other")
        rig.history.clear(includingPinned: false)
        #expect(rig.texts == ["pinned"])
        rig.history.clear(includingPinned: true)
        await rig.history.settle()
        #expect(rig.texts.isEmpty && rig.fileNames.isEmpty)
        await rig.relaunch()
        #expect(rig.texts.isEmpty)
    }

    @Test func copyStillBeingPreparedDoesNotSurviveClear() async {
        let rig = await Rig()
        rig.board.put("one")
        rig.history.check()
        rig.history.clear(includingPinned: false)
        await rig.history.settle()
        #expect(rig.texts.isEmpty && rig.fileNames.isEmpty)
    }

    @Test func deleteRemovesTheFiles() async {
        let rig = await Rig()
        await rig.copy(String(repeating: "long ", count: 2_000))
        #expect(rig.fileNames.count == 2)
        rig.history.delete(rig.history.items[0].id)
        await rig.history.settle()
        #expect(rig.fileNames.isEmpty)
    }

    @Test func tooLargeIsSkippedAndExplained() async {
        let rig = await Rig()
        await rig.copy(String(repeating: "x", count: HistoryRules.maximumTextBytes + 1))
        #expect(rig.texts.isEmpty)
        #expect(rig.history.problem?.contains("limit") == true)
        await rig.copy("small")
        #expect(rig.history.problem == nil)
    }

    // MARK: Files

    @Test func filesComeBackUnlessTheyAreGone() async throws {
        let rig = await Rig()
        let file = rig.folder.appending(path: "Ünï code.txt")
        try Data("x".utf8).write(to: file)
        rig.board.put(.files([file]), types: ["public.file-url"])
        rig.history.check()
        await rig.history.settle()
        let id = try #require(rig.history.items.first?.id)
        #expect(rig.history.items[0].title == "Ünï code.txt")
        #expect(await rig.history.copy(id))
        #expect(rig.store.current.files.map(\.path) == [file.path])
        try FileManager.default.removeItem(at: file)
        let writes = rig.board.written.count
        #expect(await rig.history.copy(id) == false)
        #expect(rig.board.written.count == writes && rig.history.problem == "The file was moved or deleted.")
    }

    @Test func imagesFromTheBoardComeBackAsTheSamePixels() async throws {
        let rig = await Rig()
        let png = testImage(width: 40, height: 20)
        rig.board.put(.image(png, type: "public.png"), types: ["public.png"])
        rig.history.check()
        await rig.history.settle()
        let item = try #require(rig.history.items.first)
        #expect(item.title == "Image, 40 × 20")
        #expect(rig.store.current == .none)
        #expect(await rig.history.copy(item.id))
        #expect(rig.board.written == [.image(png, type: "public.png")])
    }
}
