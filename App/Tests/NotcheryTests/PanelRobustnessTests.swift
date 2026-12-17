import AppKit
import Carbon.HIToolbox
import Core
import Testing
@testable import Clipboard
@testable import Notchery

private let screenA = NotchGeometry(
    screen: CGRect(x: 0, y: 0, width: 1470, height: 956), safeTop: 32,
    leftArea: CGRect(x: 0, y: 924, width: 643, height: 32), rightArea: CGRect(x: 828, y: 924, width: 642, height: 32),
    menuBarHeight: 33)
private let onNotch = CGPoint(x: 735, y: 956)
private let away = CGPoint(x: 100, y: 100)
private let png = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==")!

/// A pasteboard that says that macOS asks before each read.
@MainActor private func askingBoard() -> NSPasteboard {
    let board = NSPasteboard.withUniqueName()
    let original: AnyClass = object_getClass(board)!
    let made: AnyClass = objc_allocateClassPair(original, "AskingBoard\(UUID().uuidString.prefix(8))", 0)!
    let get: @convention(block) (AnyObject) -> Int = { _ in NSPasteboard.AccessBehavior.ask.rawValue }
    class_addMethod(made, NSSelectorFromString("accessBehavior"), imp_implementationWithBlock(get), "q@:")
    objc_registerClassPair(made)
    object_setClass(board, made)
    return board
}

private final class Drag: NSObject, NSDraggingInfo {
    let board: NSPasteboard
    init(_ board: NSPasteboard) { self.board = board }
    var draggingDestinationWindow: NSWindow? { nil }
    var draggingSourceOperationMask: NSDragOperation { .copy }
    var draggingLocation: NSPoint { .zero }
    var draggedImageLocation: NSPoint { .zero }
    var draggedImage: NSImage? { nil }
    var draggingPasteboard: NSPasteboard { board }
    var draggingSource: Any? { nil }
    var draggingSequenceNumber: Int { 1 }
    func slideDraggedImage(to screenPoint: NSPoint) {}
    override func namesOfPromisedFilesDropped(atDestination dropDestination: URL) -> [String]? { nil }
    var draggingFormation: NSDraggingFormation = .none
    var animatesToDestination = false
    var numberOfValidItemsForDrop = 1
    func enumerateDraggingItems(options enumOpts: NSDraggingItemEnumerationOptions, for view: NSView?, classes classArray: [AnyClass],
                                searchOptions: [NSPasteboard.ReadingOptionKey: Any], using block: (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void) {}
    var springLoadingHighlight: NSSpringLoadingHighlight { .none }
    func resetSpringLoading() {}
}

@MainActor private final class Panel {
    var location = away
    var buttons = 0
    let board: NSPasteboard
    let model: NotchModel
    let controller: NotchController

    init(tools: [Tool] = SampleModule.tools, context: ToolkitContext? = nil, board: NSPasteboard = .withUniqueName()) throws {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.accessory)
        self.board = board
        let made = try makeModel(tools: tools)
        if let context { model = NotchModel(geometry: screenA, registry: ToolRegistry(tools: tools), context: context) } else {
            model = made
            model.context.clipboard.changeCount = -1
        }
        let defaults = try #require(UserDefaults(suiteName: "notch-stress-\(UUID().uuidString)"))
        var read: () -> (CGPoint, Int) = { (away, 0) }
        controller = NotchController(model: model, preferences: Preferences(defaults: defaults), makeMenu: { nil },
                                     pointer: { read().0 }, pressedButtons: { read().1 }, board: board)
        read = { [weak self] in (self?.location ?? away, self?.buttons ?? 0) }
    }

    func move(to point: CGPoint) { location = point; controller.pointerChanged() }
    func copy(_ text: String) { Pasteboard.copy(text, to: board) }
    func copy(files: [URL]) { board.clearContents(); board.writeObjects(files.map { $0 as NSURL }) }
    func copyImage() { board.clearContents(); board.setData(png, forType: .png) }
    /// Command-V goes directly to the panel and not through the system.
    @discardableResult func commandV(_ characters: String = "v", ignoring: String = "v", extra: NSEvent.ModifierFlags = []) throws -> Bool {
        controller.panel.performKeyEquivalent(with: try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: extra.union(.command), timestamp: 0, windowNumber: controller.panel.windowNumber,
            context: nil, characters: characters, charactersIgnoringModifiers: ignoring, isARepeat: false, keyCode: 9)))
    }
}

private func wait(_ milliseconds: Int) async throws { try await Task.sleep(for: .milliseconds(milliseconds)) }

@MainActor private func temporaryFile(_ name: String = "a.png", _ data: Data = png) throws -> URL {
    let folder = FileManager.default.temporaryDirectory.appending(path: "notch-stress-\(UUID().uuidString)", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let file = folder.appending(path: name)
    try data.write(to: file)
    return file
}

@MainActor @Suite(.serialized) struct PanelRobustnessTests {
    // MARK: Clipboard and paste

    /// Command-V with new text must also change the suggestions.
    @Test func commandVDoesNotHideANewCopyFromTheSuggestions() async throws {
        let panel = try Panel(); defer { panel.controller.invalidate() }
        panel.copy("old")
        panel.controller.open(fromKeyboard: true)
        #expect(panel.model.input == .text("old"))
        panel.copy("new")
        #expect(try !panel.commandV())
        try await wait(1300)
        #expect(panel.model.input == .text("new"))
    }

    /// The same for a file that goes to a tool.
    @Test func pasteInAToolUpdatesTheHomeView() async throws {
        let panel = try Panel(); defer { panel.controller.invalidate() }
        let dropped = try temporaryFile("dropped.png"), copied = try temporaryFile("copied.png")
        panel.controller.open(fromKeyboard: true)
        panel.controller.container.onFiles([dropped])
        panel.model.open(SampleModule.tools[0])
        panel.copy(files: [copied])
        _ = try panel.commandV()
        panel.model.goHome()
        try await wait(1300)
        #expect(panel.model.input.files.map(\.lastPathComponent) == ["copied.png"])
    }

    @Test func pastedFilesSurviveTheHistory() async throws {
        let panel = try Panel(); defer { panel.controller.invalidate() }
        let history = ClipboardHistory(files: HistoryFiles(folder: try temporaryFile().deletingLastPathComponent()),
                                       store: panel.model.context.clipboard, board: SystemBoard(board: panel.board))
        await history.load()
        let file = try temporaryFile("é ü %20 ☃.png")
        let reference = try #require((file as NSURL).fileReferenceURL())
        for urls in [[file], [file.deletingLastPathComponent()], [reference], [URL(filePath: "/nope/missing.png")]] {
            panel.copy(files: urls)
            panel.controller.open(fromKeyboard: true)
            #expect(try panel.commandV())
            let given = panel.model.input
            #expect(!given.files.isEmpty && panel.model.isInputGiven)
            history.check()
            try await wait(700)
            #expect(panel.model.isInputGiven, "\(urls)")
            #expect(panel.model.input == given)
            panel.controller.close()
        }
        panel.copyImage()
        panel.controller.open(fromKeyboard: true)
        #expect(try panel.commandV())
        history.check()
        try await wait(700)
        #expect(panel.model.isInputGiven)
        panel.model.input.files.filter(PastedImage.contains).forEach { try? FileManager.default.removeItem(at: $0) }
        await history.settle()
    }

    /// The two readers do not agree about a clipboard with only an address. Thus a drop is lost without a new copy.
    @Test func droppedFilesStayWhenTheHistoryReadsTheSameCopy() async throws {
        let panel = try Panel(); defer { panel.controller.invalidate() }
        let history = ClipboardHistory(files: HistoryFiles(folder: try temporaryFile().deletingLastPathComponent()),
                                       store: panel.model.context.clipboard, board: SystemBoard(board: panel.board))
        await history.load()
        panel.board.clearContents()
        panel.board.setString("https://example.com", forType: .URL)
        panel.controller.open(fromKeyboard: true)
        panel.controller.container.onFiles([try temporaryFile("dropped.png")])
        history.check()
        try await wait(700)
        #expect(panel.model.input.files.map(\.lastPathComponent) == ["dropped.png"])
        await history.settle()
    }

    /// A quick drop ends before the panel opens.
    @Test func aQuickDropOnTheClosedNotchIsNotLost() async throws {
        let panel = try Panel(); defer { panel.controller.invalidate() }
        panel.copy("clipboard")
        let drag = Drag(.withUniqueName())
        drag.board.clearContents()
        drag.board.writeObjects([try temporaryFile("dropped.png") as NSURL])
        panel.location = onNotch
        panel.buttons = 1
        #expect(panel.controller.container.draggingEntered(drag) == .copy)
        try await wait(100)
        panel.buttons = 0
        #expect(panel.controller.container.performDragOperation(drag))
        try await wait(500)
        #expect(panel.model.isOpen, "The app accepted the files but shows nothing")
        // The user then moves the pointer, which opens the panel.
        panel.controller.pointerChanged()
        try await wait(500)
        #expect(panel.model.isOpen)
        #expect(panel.model.input.files.map(\.lastPathComponent) == ["dropped.png"])
    }

    @Test func aLateMarkerRemovesTheImageFile() async throws {
        let panel = try Panel(); defer { panel.controller.invalidate() }
        panel.copyImage()
        let count = panel.board.changeCount
        panel.controller.open(fromKeyboard: true)
        let file = try #require(panel.model.input.files.first)
        defer { try? FileManager.default.removeItem(at: file) }
        panel.board.setString("", forType: Pasteboard.concealed)
        #expect(panel.board.changeCount == count)
        #expect(Pasteboard.isPrivate(panel.board))
        try await wait(1300)
        #expect(panel.model.input == .none, "open panel")
        panel.controller.close()
        panel.controller.open(fromKeyboard: true)
        #expect(panel.model.input == .none, "after it opens again")
        #expect(try !panel.commandV(), "Command-V gives private content to a tool")
        #expect(!FileManager.default.fileExists(atPath: file.path), "private image stays on the disk")
    }

    /// The history removes its item, and the image file must also go.
    @Test func theHistoryAlsoRemovesTheImageFileAfterALateMarker() async throws {
        let panel = try Panel(); defer { panel.controller.invalidate() }
        let history = ClipboardHistory(files: HistoryFiles(folder: try temporaryFile().deletingLastPathComponent()),
                                       store: panel.model.context.clipboard, board: SystemBoard(board: panel.board))
        await history.load()
        panel.copyImage()
        panel.controller.open(fromKeyboard: true)
        let file = try #require(panel.model.input.files.first)
        defer { try? FileManager.default.removeItem(at: file) }
        history.check()
        await history.settle()
        #expect(history.items.count == 1)
        panel.board.setString("", forType: Pasteboard.concealed)
        history.check()
        #expect(history.items.isEmpty)
        try await wait(700)
        #expect(panel.model.input == .none)
        #expect(!FileManager.default.fileExists(atPath: file.path))
        await history.settle()
    }

    @Test func excludedAppsDoNotGetAnImageFile() async throws {
        let panel = try Panel(); defer { panel.controller.invalidate() }
        let vault = SourceApp(bundleID: "com.bitwarden.desktop", name: "Bitwarden")
        let history = ClipboardHistory(files: HistoryFiles(folder: try temporaryFile().deletingLastPathComponent()),
                                       store: panel.model.context.clipboard, board: SystemBoard(board: panel.board), frontApp: vault)
        await history.load()
        panel.copyImage()
        history.check()
        #expect(history.items.isEmpty)
        panel.controller.open(fromKeyboard: true)
        let files = panel.model.input.files
        #expect(files.isEmpty)
        files.filter(PastedImage.contains).forEach { try? FileManager.default.removeItem(at: $0) }
    }

    /// A new copy must replace the file of the previous image.
    @Test func imageFilesDoNotCollect() async throws {
        let panel = try Panel(); defer { panel.controller.invalidate() }
        var made: Set<URL> = []
        for _ in 0..<20 {
            panel.copyImage()
            panel.controller.open(fromKeyboard: true)
            made.formUnion(panel.model.input.files)
            panel.controller.close()
        }
        #expect(!made.isEmpty)
        let left = made.filter { FileManager.default.fileExists(atPath: $0.path) }
        #expect(left.count <= 1, "\(left.count) files stay after their copies are gone")
        left.forEach { try? FileManager.default.removeItem(at: $0) }
    }

    /// When macOS asks, the Paste button must not give an earlier copy.
    @Test func pasteButtonDoesNotOfferAnOldCopyWhenMacOSAsks() async throws {
        let board = askingBoard()
        #expect(Pasteboard.access(board) == .asks)
        let panel = try Panel(board: board); defer { panel.controller.invalidate() }
        let old = try temporaryFile("old.png"), new = try temporaryFile("new.png")
        panel.copy(files: [old])
        panel.controller.open(fromKeyboard: true)
        #expect(panel.model.input == .none)
        #expect(try panel.commandV())
        panel.controller.close()
        panel.copy(files: [new])
        panel.controller.open(fromKeyboard: true)
        try await wait(700)
        // FileDropArea pastes the files in `current`, and the home view suggests tools for them.
        #expect(panel.model.context.clipboard.current.files.map(\.lastPathComponent) != ["old.png"])
        #expect(panel.model.input.files.map(\.lastPathComponent) != ["old.png"])
    }

    @Test func commandVWorksWithOtherKeyboards() throws {
        let panel = try Panel(); defer { panel.controller.invalidate() }
        panel.copy(files: [try temporaryFile()])
        panel.controller.open(fromKeyboard: true)
        #expect(try panel.commandV())
        // The characters that the installed macOS layouts give for the V key with Command.
        func characters(_ id: String, modifiers: UInt32) -> String? {
            let list = TISCreateInputSourceList([kTISPropertyInputSourceID!: id] as CFDictionary, true)?.takeRetainedValue() as? [TISInputSource]
            guard let source = list?.first, let pointer = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return nil }
            let data = Unmanaged<CFData>.fromOpaque(pointer).takeUnretainedValue() as Data
            var dead: UInt32 = 0, length = 0, out = [UniChar](repeating: 0, count: 4)
            data.withUnsafeBytes { bytes in
                _ = UCKeyTranslate(bytes.bindMemory(to: UCKeyboardLayout.self).baseAddress!, 9, UInt16(kUCKeyActionDown), modifiers,
                                   UInt32(LMGetKbdType()), OptionBits(kUCKeyTranslateNoDeadKeysBit), &dead, 4, &length, &out)
            }
            return String(utf16CodeUnits: out, count: length)
        }
        for id in ["com.apple.keylayout.Russian", "com.apple.keylayout.Greek", "com.apple.keylayout.Hebrew", "com.apple.keylayout.Arabic"] {
            guard let command = characters(id, modifiers: UInt32(cmdKey >> 8)), let plain = characters(id, modifiers: 0) else { continue }
            print("layout", id, "command:", command, "plain:", plain)
            #expect(try panel.commandV(command, ignoring: plain), "\(id)")
        }
    }

    @Test func capsLockDoesNotStopCommandV() throws {
        let panel = try Panel(); defer { panel.controller.invalidate() }
        panel.copy(files: [try temporaryFile()])
        panel.controller.open(fromKeyboard: true)
        let key = try #require(CGEvent(keyboardEventSource: nil, virtualKey: 9, keyDown: true))
        key.flags = [.maskCommand, .maskAlphaShift]
        let event = try #require(NSEvent(cgEvent: key))
        print("caps lock gives", event.charactersIgnoringModifiers ?? "nil", event.characters ?? "nil")
        #expect(panel.controller.panel.performKeyEquivalent(with: event))
    }

    @Test func realToolsTakePastedFiles() async throws {
        let tools = Modules.all.flatMap { $0.tools }
        let panel = try Panel(tools: tools); defer { panel.controller.invalidate() }
        let image = try temporaryFile("photo.png")
        panel.copy(files: [image])
        panel.controller.open(fromKeyboard: true)
        for tool in tools where tool.match(.files([image])) >= 0.5 {
            panel.model.open(tool)
            guard case .tool(_, let input) = panel.model.route else { continue }
            #expect(input == .none, "\(tool.id) opens with copied content")
            try await wait(300)
            #expect(try panel.commandV(), "\(tool.id)")
        }
        // After a fast change between tools, no closed tool gets the files.
        for _ in 0..<60 { panel.model.open(tools.randomElement()!); try await wait(5) }
        panel.model.goHome()
        try await wait(500)
        #expect(!panel.model.pasteTargets.paste([image]))
    }

    /// `match` is slow for large text. During that time, the view shows the old suggestions with the new content.
    @Test func suggestionsAreNotForTheEarlierCopy() async throws {
        let json = Tool(id: "json", name: "JSON", summary: "", inputLabel: "JSON", symbol: "x", category: .devText,
                        match: { input in if input.text == "slow" { Thread.sleep(forTimeInterval: 1) ; return 0 }; return input.text == "{}" ? 1 : 0 },
                        makeView: { _ in SampleModule.tools[0].makeView(.none) })
        let model = try makeModel(tools: [json])
        model.setInput(.text("{}"))
        try await wait(300)
        #expect(model.inputLabel == "JSON copied")
        model.setInput(.text("slow"))
        try await wait(300)
        #expect(model.inputLabel != "JSON copied")
    }

    // MARK: Open and close

    /// A long conversion must still show its result when the user comes back after the usual time.
    @Test func aToolWithWorkStaysAfterThePanelCloses() async throws {
        let panel = try Panel(); defer { panel.controller.invalidate() }
        panel.controller.keepContent = .milliseconds(100)
        let job = FileJob()
        job.run { _ in try await Task.sleep(for: .milliseconds(900)); return [] }
        panel.controller.open(fromKeyboard: true)
        panel.model.open(SampleModule.tools[0])
        panel.controller.close()
        try await wait(500)
        #expect(panel.model.isShowing(SampleModule.tools[0]), "the work continues")
        for _ in 0..<300 where job.isRunning { try await wait(10) }
        try await wait(500)
        #expect(!panel.model.isShowing(SampleModule.tools[0]), "the work is complete")
    }

    /// The user drags a file from one display to the other. Two panels are open, and only one can have the Escape key.
    @Test func escapeWorksAfterTheOtherPanelCloses() async throws {
        func isEscapeTaken() -> Bool { HotKey(.init(keyCode: 53, modifiers: [])) {} == nil }
        #expect(!isEscapeTaken())
        let first = try Panel(), second = try Panel(context: first.model.context, board: first.board)
        defer { first.controller.invalidate(); second.controller.invalidate() }
        first.controller.open(fromKeyboard: false)
        #expect(isEscapeTaken())
        second.controller.open(fromKeyboard: false)
        first.controller.close()
        try await wait(200)
        #expect(second.model.isOpen && !first.model.isOpen)
        #expect(isEscapeTaken(), "Escape does nothing for the panel that is open")
    }

    @Test func thousandsOfRandomActions() async throws {
        var generator = SystemRandomNumberGenerator()
        weak var weakController: NotchController?, weakModel: NotchModel?, weakPanel: NSPanel?
        do {
            let panel = try Panel(tools: Modules.all.flatMap { $0.tools }.filter { $0.category != .media && $0.category != .clipboard })
            weakController = panel.controller; weakModel = panel.model; weakPanel = panel.controller.panel
            let file = try temporaryFile()
            for step in 0..<4000 {
                switch Int.random(in: 0..<15, using: &generator) {
                case 0: panel.move(to: onNotch)
                case 1: panel.move(to: away)
                case 2: panel.controller.open(fromKeyboard: true)
                case 3: panel.controller.open(fromKeyboard: false)
                case 4: panel.controller.close()
                case 5: panel.controller.toggle()
                case 6: panel.copy("text \(step)")
                case 7: panel.copy(files: [file])
                case 8: _ = try panel.commandV()
                case 9: panel.model.open(panel.model.registry.tools.randomElement(using: &generator)!)
                case 10: panel.model.goHome()
                case 11: panel.model.contentHeight = .random(in: 0...500)
                case 12: panel.model.context.notch.hold("x")
                case 13: panel.model.context.notch.release("x")
                default: panel.controller.container.onFiles([file])
                }
                if step % 7 == 0 { try await wait(Int.random(in: 0...4)) }
            }
            panel.model.context.notch.release("x")
            panel.controller.close()
            try await wait(1200)
            #expect(!panel.model.isOpen)
            #expect(panel.controller.panel.frame == screenA.windowFrame(screenA.closedSize(showsActivity: false), margin: NotchGeometry.closedMargin))
            panel.controller.open(fromKeyboard: false)
            #expect(panel.controller.panel.frame.height > 60)
            #expect(panel.model.input.files == [file] || panel.model.input.text != nil)
            #expect(!panel.model.isInputGiven)
            panel.controller.invalidate()
        }
        for _ in 0..<40 where weakController != nil || weakModel != nil || weakPanel != nil { try await wait(100) }
        #expect(weakController == nil, "controller leaks")
        #expect(weakModel == nil, "model leaks")
        #expect(weakPanel == nil, "panel leaks")
        #expect(HotKey(.init(keyCode: 53, modifiers: [])) {} != nil, "Escape stays taken")
    }

    // MARK: Speed

    @Test func largeClipboardsDoNotStopTheMainThread() async throws {
        let clock = ContinuousClock()
        let panel = try Panel(tools: Modules.all.flatMap { $0.tools }); defer { panel.controller.invalidate() }
        func measure(_ name: String, _ put: (NSPasteboard) -> Void) async throws {
            panel.board.clearContents()
            put(panel.board)
            let opening = clock.measure { panel.controller.open(fromKeyboard: false) }
            var longest = Duration.zero
            let start = clock.now
            while clock.now - start < .seconds(3) {
                let before = clock.now
                try await wait(5)
                longest = max(longest, clock.now - before)
            }
            print("STALL \(name): open \(opening), longest later stop \(longest)")
            #expect(opening < .seconds(4), "\(name)")
            #expect(longest < .seconds(4), "\(name)")
            panel.model.input.files.filter(PastedImage.contains).forEach { try? FileManager.default.removeItem(at: $0) }
            panel.controller.close()
            try await wait(600)
        }
        try await measure("small text") { $0.setString("hello", forType: .string) }
        try await measure("20 MB PNG") { $0.setData(png + Data(count: 20 << 20), forType: .png) }
        // A picture of a 5K display without compression.
        try await measure("59 MB TIFF") { $0.setData(Data(count: 5120 * 2880 * 4), forType: .tiff) }
        try await measure("30 MB text") { $0.setString(String(repeating: "let x = {1, 2}; \n", count: 1_900_000), forType: .string) }
        try await measure("30 MB spaces") { $0.setString(String(repeating: " ", count: 30 << 20), forType: .string) }
        try await measure("10000 files") { $0.writeObjects((0..<10_000).map { URL(filePath: "/tmp/nope/\($0).png") as NSURL }) }
    }
}
