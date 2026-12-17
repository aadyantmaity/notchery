import AppKit
import AVFoundation
import Core
import PDFKit
import SwiftUI
import Testing
@testable import Clipboard
@testable import Media
@testable import Notchery

/// Measurements of the app at run time. They print numbers and have no limits. They need some minutes, thus they run only with DIAGNOSTICS=1.
private let chosen = ProcessInfo.processInfo.environment["DIAGNOSTICS"] ?? ""
private let isOn = !chosen.isEmpty
private func runs(_ name: String) -> Bool { chosen == "1" || chosen.contains(name) }
private let rounds = Int(ProcessInfo.processInfo.environment["DIAGNOSTICS_ROUNDS"] ?? "") ?? 10
private func say(_ text: String) { print("DIAGNOSTICS " + text); fflush(stdout) }

private func footprintMB() -> Double {
    var info = task_vm_info_data_t()
    var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
    _ = withUnsafeMutablePointer(to: &info) { $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) } }
    return (Double(info.phys_footprint) / 104_857.6).rounded() / 10
}
private func processorSeconds() -> Double {
    var usage = rusage()
    getrusage(RUSAGE_SELF, &usage)
    return Double(usage.ru_utime.tv_sec + usage.ru_stime.tv_sec) + Double(usage.ru_utime.tv_usec + usage.ru_stime.tv_usec) / 1e6
}
private func threadCount() -> Int {
    var threads: thread_act_array_t?
    var count = mach_msg_type_number_t(0)
    task_threads(mach_task_self_, &threads, &count)
    if let threads {
        for index in 0..<Int(count) { mach_port_deallocate(mach_task_self_, threads[index]) }
        vm_deallocate(mach_task_self_, vm_address_t(UInt(bitPattern: threads)), vm_size_t(Int(count) * MemoryLayout<thread_t>.stride))
    }
    return Int(count)
}

/// Samples this process. DIAGNOSTICS_SAMPLES is the folder for the reports.
private func sample(_ name: String) {
    guard let folder = ProcessInfo.processInfo.environment["DIAGNOSTICS_SAMPLES"] else { return }
    let process = Process()
    process.executableURL = URL(filePath: "/usr/bin/sample")
    process.arguments = ["\(getpid())", "2", "-mayDie", "-file", folder + "/sample-" + name + ".txt"]
    process.standardOutput = FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice
    try? process.run()
}

/// Measures how long the main thread does not answer.
private final class Watchdog: @unchecked Sendable {
    private let lock = NSLock()
    private var label = ""
    private var worst: [String: Double] = [:]
    private var isStopped = false
    func mark(_ text: String) { lock.withLock { label = text } }
    func start() {
        Thread.detachNewThread { [self] in
            while !lock.withLock({ isStopped }) {
                let sent = DispatchTime.now(), answered = DispatchSemaphore(value: 0)
                let before = lock.withLock { label }
                DispatchQueue.main.async { answered.signal() }
                answered.wait()
                let wait = Double(DispatchTime.now().uptimeNanoseconds - sent.uptimeNanoseconds) / 1e6
                lock.withLock { worst[before] = max(worst[before] ?? 0, wait) }
                usleep(5_000)
            }
        }
    }
    func stop() -> [(String, Double)] { lock.withLock { isStopped = true; return worst.filter { $0.value > 100 }.sorted { $0.value > $1.value } } }
}

/// A screen that does not exist. Thus the panels do not cover the work of the user.
private let elsewhere = NotchGeometry(
    screen: CGRect(x: 30_000, y: 30_000, width: 1470, height: 956), safeTop: 32,
    leftArea: CGRect(x: 30_000, y: 30_924, width: 643, height: 32), rightArea: CGRect(x: 30_828, y: 30_924, width: 642, height: 32), menuBarHeight: 33)

@MainActor private final class Stage {
    let folder = FileManager.default.temporaryDirectory.appending(path: "notch-attack-\(UUID().uuidString)", directoryHint: .isDirectory)
    let board = NSPasteboard(name: .init("notch-attack-\(UUID().uuidString)"))
    let model: NotchModel
    let history: ClipboardHistory
    private(set) var controller: NotchController!
    let defaults = UserDefaults(suiteName: "notch-attack")!
    var pointer = CGPoint.zero

    private static var isFirst = true
    init(onScreen: Bool = false) async throws {
        let place = onScreen ? NSScreen.main.map { NotchGeometry($0) } ?? elsewhere : elsewhere
        // The other suites run at the same time and measure the mouse and the focus.
        if Self.isFirst { Self.isFirst = false; try await Task.sleep(for: .seconds(20)) }
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.accessory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let paths = ToolkitPaths(support: folder.appending(path: "support"))
        let context = ToolkitContext(paths: paths)
        board.clearContents()
        let history = ClipboardHistory(files: HistoryFiles(folder: folder.appending(path: "clipboard")), store: context.clipboard, board: SystemBoard(board: board))
        self.history = history
        // The history of the app uses the real clipboard. Thus this replaces it.
        let tools = Modules.all.flatMap { $0.tools }.map { tool in
            tool.id != "clipboard-history" ? tool : Tool(id: tool.id, name: tool.name, summary: tool.summary, symbol: tool.symbol, category: tool.category) { _ in
                AnyView(HistoryView(history: history))
            }
        }
        model = NotchModel(geometry: place, registry: ToolRegistry(tools: tools), context: context)
        // No hot key for Escape and no keyboard focus, thus the user can continue to work.
        context.notch.hold("attack")
        await history.load()
        makeController()
        if runs("layoutAndLabels") {
            NSApp.accessibilitySetValue(true, forAttribute: .init(rawValue: "AXEnhancedUserInterface"))
            NSApp.accessibilitySetValue(true, forAttribute: .init(rawValue: "AXManualAccessibility"))
        }
    }
    func makeController() {
        controller = NotchController(model: model, preferences: Preferences(defaults: defaults), makeMenu: { nil },
                                     pointer: { [unowned self] in pointer }, pressedButtons: { 0 }, board: board)
    }
    func end() {
        controller.invalidate()
        history.stop()
        board.releaseGlobally()
        try? FileManager.default.removeItem(at: folder)
    }
    var tools: [Tool] { model.registry.tools }

    var views: [NSView] {
        var all: [NSView] = [controller.container], index = 0
        while index < all.count { all += all[index].subviews; index += 1 }
        return all
    }
    func type(_ text: String) -> Int {
        let fields = views.filter { $0 is NSTextView || $0 is NSTextField }
        var count = 0
        for field in fields {
            if let view = field as? NSTextView, view.isEditable, !view.isFieldEditor {
                view.insertText(text, replacementRange: NSRange(location: view.string.utf16.count, length: 0)); count += 1
            } else if let view = field as? NSTextField, view.isEditable, controller.panel.makeFirstResponder(view), let editor = view.currentEditor() as? NSTextView {
                editor.insertText(text, replacementRange: NSRange(location: editor.string.utf16.count, length: 0)); count += 1
            }
        }
        controller.panel.makeFirstResponder(controller.container)
        return count
    }
    struct Element { var role: String; var label: String; var value: String; var frame: CGRect; var object: NSObject; var isEnabled: Bool }
    var elements: [Element] {
        var found: [Element] = [], seen = 0
        func walk(_ any: Any, _ depth: Int) {
            guard let object = any as? NSObject, let item = any as? any NSAccessibilityProtocol, depth < 60, seen < 4_000 else { return }
            seen += 1
            let texts = [item.accessibilityLabel(), item.accessibilityTitle(), (any as? NSCell)?.controlView?.accessibilityLabel(), (item.accessibilityTitleUIElement() as? any NSAccessibilityProtocol)?.accessibilityLabel(), item.accessibilityHelp()].compactMap(\.self).filter { !$0.isEmpty }
            found.append(Element(role: item.accessibilityRole()?.rawValue ?? "", label: texts.first ?? "", value: (item.accessibilityValue() as? String) ?? "",
                                 frame: item.accessibilityFrame(), object: object, isEnabled: item.isAccessibilityEnabled()))
            for child in item.accessibilityChildren() ?? [] { walk(child, depth + 1) }
        }
        if let content = controller.container.content { walk(content, 0) }
        return found
    }
    func wait(_ milliseconds: Int) async throws { try await Task.sleep(for: .milliseconds(milliseconds)) }
}

@MainActor private func makeFiles(_ folder: URL) async throws -> [String: [URL]] {
    var files: [String: [URL]] = [:]
    let long = "A very long name that does not fit in one line of the panel because it is much too long for it"
    let picture = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 800, pixelsHigh: 600, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    let png = folder.appending(path: long + ".png")
    try picture.representation(using: .png, properties: [:])!.write(to: png)
    files["images"] = [png]
    let data = NSMutableData(), view = NSView(frame: CGRect(x: 0, y: 0, width: 300, height: 400))
    data.append(view.dataWithPDF(inside: view.bounds))
    var pdfs: [URL] = []
    for number in 0..<3 { let url = folder.appending(path: "\(long) \(number).pdf"); try (data as Data).write(to: url); pdfs.append(url) }
    files["pdfs"] = pdfs
    // 2 s of a tone.
    let wav = folder.appending(path: long + ".wav")
    try autoreleasepool {
        let format = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 1)!
        let file = try AVAudioFile(forWriting: wav, settings: [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 44_100, AVNumberOfChannelsKey: 1, AVLinearPCMBitDepthKey: 16])
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 88_200)!
        buffer.frameLength = 88_200
        for index in 0..<88_200 { buffer.floatChannelData![0][index] = Float(sin(Double(index) / 44_100 * 2 * .pi * 440)) * 0.3 }
        try file.write(from: buffer)
    }
    files["sound"] = [wav]
    let movie = folder.appending(path: long + ".mov")
    let writer = try AVAssetWriter(outputURL: movie, fileType: .mov)
    let input = AVAssetWriterInput(mediaType: .video, outputSettings: [AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 640, AVVideoHeightKey: 360])
    let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input)
    writer.add(input)
    #expect(writer.startWriting())
    writer.startSession(atSourceTime: .zero)
    for frame in 0..<60 {
        while !input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(2)) }
        var made: CVPixelBuffer?
        CVPixelBufferCreate(nil, 640, 360, kCVPixelFormatType_32BGRA, [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &made)
        adaptor.append(made!, withPresentationTime: CMTime(value: CMTimeValue(frame), timescale: 30))
    }
    input.markAsFinished()
    await writer.finishWriting()
    files["movie"] = [movie]
    return files
}

private let texts: [String] = [
    "", "{\"a\": [1, 2, {\"b\": null}], \"name\": \"x\"}", "[{\"a\":1,\"b\":2},{\"a\":3}]", "{\"broken\": [1, 2", "a: 1\nb:\n  - x\n  - y: [1, 2", "select a, b from t join u on t.id = u.id where x = 'y' order by 1",
    "12 * (3 + 4) - 15%", "5 miles to km", "2024-02-29 to 2026-12-16", "https://example.com/" + String(repeating: "path/", count: 40),
    String(repeating: "W", count: 3_000), (0..<400).map { "line \($0)" }.joined(separator: "\n"), "العربية עברית 日本語 👩‍👩‍👧‍👦 e\u{301}",
]

@Suite(.serialized, .enabled(if: isOn)) @MainActor struct Diagnostics {
    private func input(for tool: Tool, _ files: [String: [URL]], _ round: Int) -> ToolInput {
        switch tool.category {
        case .images: round % 3 == 0 ? .none : .files(files["images"]!)
        case .pdfs: round % 3 == 0 ? .none : .files(round % 3 == 1 ? [files["pdfs"]![0]] : files["pdfs"]!)
        case .media: round % 3 == 0 ? .none : .files(tool.id == "video-converter" || round % 3 == 1 ? files["movie"]! : files["sound"]!)
        default: round % texts.count == 0 ? .none : .text(texts[round % texts.count])
        }
    }

    @Test(.enabled(if: runs("endurance"))) func endurance() async throws {
        let stage = try await Stage()
        defer { stage.end() }
        let files = try await makeFiles(stage.folder), dog = Watchdog()
        for number in 0..<30 {
            stage.board.clearContents(); stage.board.setString("copy \(number) " + texts[number % texts.count], forType: .string); stage.history.check(); try await stage.wait(10)
        }
        say("tools \(stage.tools.count), history \(stage.history.items.count), start footprint \(footprintMB()) MB, threads \(threadCount())")
        #expect(stage.tools.count == 31)
        dog.start()
        var typed = 0, opened = 0, highest: CGFloat = 0, sizes: [String] = []
        for round in 0..<rounds {
            for tool in stage.tools {
                dog.mark("\(tool.id) round \(round % texts.count)")
                stage.controller.open(fromKeyboard: false)
                stage.model.open(tool, input: input(for: tool, files, round))
                opened += 1
                try await stage.wait(round == 0 ? 60 : 25)
                typed += stage.type(texts[(round + 5) % texts.count])
                try await stage.wait(15)
                highest = max(highest, stage.controller.panel.frame.height)
                if opened % 3 == 0 { stage.controller.close(); try await stage.wait(5); stage.controller.toggle(); stage.controller.close() } else if opened % 3 == 1 { stage.model.goHome(); try await stage.wait(5) }
            }
            if round % 5 == 4 {
                dog.mark("home")
                stage.model.goHome(); stage.controller.close()
                try await stage.wait(700)
                sizes.append("\(footprintMB())/\(threadCount())")
            }
        }
        say("opened \(opened), typed into \(typed) fields, highest window \(highest)")
        say("MB/threads each 5 rounds: \(sizes.joined(separator: " "))")
        for (label, wait) in dog.stop().prefix(40) { say("main thread stopped \(Int(wait)) ms: \(label)") }
        if ProcessInfo.processInfo.environment["DIAGNOSTICS_PAUSE"] != nil { say("PAUSE \(getpid())"); try await Task.sleep(for: .seconds(40)) }
    }

    /// Opens one tool many times. The run loop of the test process keeps closed text views in memory, but the run loop of
    /// an app does not. Thus examine growth again in a real app before you believe it. The first 20 times fill the caches of the system.
    @Test(.enabled(if: runs("growthPerTool"))) func growthPerTool() async throws {
        let stage = try await Stage()
        defer { stage.end() }
        let files = try await makeFiles(stage.folder)
        func open(_ tool: Tool?, _ count: Int) async throws {
            for round in 0..<count {
                stage.controller.open(fromKeyboard: false)
                if let tool { stage.model.open(tool, input: input(for: tool, files, 1 + round % 2)) } else { stage.model.open(.category(.media)) }
                try await stage.wait(25)
                if round % 3 == 0 { stage.controller.close() }
                stage.model.goHome()
                try await stage.wait(5)
            }
            try await stage.wait(600)
        }
        for tool in stage.tools { try await open(tool, 10) }
        var growth: [(String, Double)] = []
        for tool in [nil] + stage.tools.map(Optional.some) {
            try await open(tool, 20)
            let before = footprintMB()
            try await open(tool, 100)
            growth.append((tool?.id ?? "no tool", ((footprintMB() - before) * 10).rounded() / 10))
        }
        say("MB for 100 openings: \(growth.sorted { $0.1 > $1.1 }.map { "\($0.0) \($0.1)" })")
        guard let folder = ProcessInfo.processInfo.environment["DIAGNOSTICS_SAMPLES"] else { return }
        for (tool, arguments) in [("heap", ["-s", "\(getpid())"]), ("leaks", ["\(getpid())"])] {
            let path = folder + "/" + tool + "-app.txt"
            FileManager.default.createFile(atPath: path, contents: nil)
            let process = Process()
            process.executableURL = URL(filePath: "/usr/bin/" + tool)
            process.arguments = arguments
            process.standardOutput = FileHandle(forWritingAtPath: path)
            process.standardError = process.standardOutput
            try process.run()
            for _ in 0..<300 where process.isRunning { try await stage.wait(100) }
        }
    }

    @Test(.enabled(if: runs("layoutAndLabels"))) func layoutAndLabels() async throws {
        let stage = try await Stage()
        defer { stage.end() }
        let files = try await makeFiles(stage.folder)
        for number in 0..<12 {
            stage.board.clearContents(); stage.board.setString("copy \(number) " + texts[number % texts.count], forType: .string); stage.history.check(); try await stage.wait(10)
        }
        stage.controller.open(fromKeyboard: false)
        let safe = ["Show result", "Edit input", "Edit text", "Edit texts", "Compare", "Show matches", "Merge", "Compress", "Split", "Rotate", "Add numbers", "Convert", "Make MP3", "Trim", "Clear…", "Pinned", "Check", "Exact",
                    "New", "Window ", "Roll", "Flip", "Decode", "Age", "Show more", "Crop", "Fill", "Fit"]
        var heights: [String: CGFloat] = [:], wide: Set<String> = [], unnamed: Set<String> = [], buttons: Set<String> = []
        func check(_ tool: Tool, _ state: String) {
            let panel = stage.model.geometry.visibleFrame(stage.model.visibleSize)
            for item in stage.elements where item.frame.width > 0 && item.frame.height > 0 {
                let role = item.role
                if ["AXButton", "AXTextField", "AXTextArea", "AXCheckBox", "AXRadioButton", "AXPopUpButton", "AXSlider", "AXIncrementor", "AXMenuButton", "AXStaticText", "AXImage"].contains(role) {
                    if item.frame.minX < panel.minX - 1 || item.frame.maxX > panel.maxX + 1 {
                        wide.insert("\(tool.id) [\(state)] \(role) “\(item.label.prefix(30))” x \(Int(item.frame.minX - panel.minX))...\(Int(item.frame.maxX - panel.minX)) of 0...360")
                    }
                    if role != "AXStaticText", role != "AXImage", item.label.isEmpty { unnamed.insert("\(tool.id) \(role) \(type(of: item.object)) of \((item.object as? NSCell).flatMap { $0.controlView }.map { "\(type(of: $0))" } ?? "-")") }
                }
                if role == "AXButton" || role == "AXRadioButton" { buttons.insert(item.label) }
            }
        }
        for tool in stage.tools {
            for round in 0..<texts.count {
                let given = input(for: tool, files, round)
                if [.images, .pdfs, .media].contains(tool.category), round > 2 { break }
                stage.model.open(tool, input: given)
                try await stage.wait(80)
                check(tool, "\(round)")
                do {
                    let view = tool.makeView(given).environment(stage.model.context).environment(\.pasteTargets, stage.model.pasteTargets).environment(\.colorScheme, .dark)
                    let size = NSHostingController(rootView: AnyView(view)).sizeThatFits(in: CGSize(width: 336, height: 10_000))
                    if size.width > 336.5 { wide.insert("\(tool.id) [\(round)] ideal width \(size.width) of 336") }
                }
                let panel = stage.model.geometry.visibleFrame(stage.model.visibleSize)
                for view in stage.views where (view is NSControl || view is NSScrollView || view is NSTextView) && !view.isHiddenOrHasHiddenAncestor && view.visibleRect.width > 0 {
                    let frame = stage.controller.panel.convertToScreen(view.convert(view.bounds, to: nil))
                    var parent = view.superview, isInScroll = false
                    while let some = parent { if some is NSTextView || (some is NSClipView && some.superview?.superview?.superview.map { "\(type(of: $0))".contains("TextEditor") } == true) { isInScroll = true }; parent = some.superview }
                    if !isInScroll, !(view is NSTextView), frame.minX < panel.minX - 1 || frame.maxX > panel.maxX + 1 { wide.insert("\(tool.id) [\(round)] \(type(of: view)) \(frame.minX - panel.minX)...\(frame.maxX - panel.minX)") }
                }
                heights[tool.id] = max(heights[tool.id] ?? 0, stage.model.contentHeight)
                // Pushes the buttons that change only this view or make files in the temporary folder.
                for name in safe {
                    guard let item = stage.elements.first(where: { ["AXButton", "AXRadioButton", "AXCheckBox"].contains($0.role) && $0.label == name && $0.isEnabled }) else { continue }
                    _ = (item.object as? any NSAccessibilityProtocol)?.accessibilityPerformPress()
                    try await stage.wait(60)
                    check(tool, "\(round) after \(name)")
                }
                _ = stage.type("9")
                try await stage.wait(30)
                check(tool, "\(round) typed")
            }
        }
        say("elements in the last view \(stage.elements.count), buttons \(buttons.sorted())")
        say("highest contents: \(heights.sorted { $0.value > $1.value }.map { "\($0.key) \(Int($0.value))" })")
        for text in wide.sorted().prefix(60) { say("WIDE \(text)") }
        for text in unnamed.sorted().prefix(60) { say("UNNAMED \(text)") }
    }

    @Test(.enabled(if: runs("processorUseWhileClosedAndOpen"))) func processorUseWhileClosedAndOpen() async throws {
        let stage = try await Stage()
        defer { stage.end() }
        let files = try await makeFiles(stage.folder)
        func use(_ milliseconds: Int) async throws -> Double {
            let start = processorSeconds()
            try await stage.wait(milliseconds)
            return ((processorSeconds() - start) / Double(milliseconds) * 100_000).rounded() / 100
        }
        say("idle, closed: \(try await use(3_000)) %")
        var busy: [String] = []
        for tool in stage.tools {
            stage.controller.open(fromKeyboard: false)
            stage.model.open(tool, input: input(for: tool, files, 1))
            try await stage.wait(1_200)
            let open = try await use(1_200)
            stage.controller.close()
            try await stage.wait(900)
            let closed = try await use(1_500)
            if open > 1.5 || closed > 0.7 { busy.append("\(tool.id) open \(open) % closed \(closed) %") }
        }
        say("processor: \(busy)")
    }

    @Test(.enabled(if: runs("recordingWhileThePanelIsClosed")), arguments: [false, true]) func recordingWhileThePanelIsClosed(onScreen: Bool) async throws {
        let stage = try await Stage(onScreen: onScreen)
        defer { stage.end() }
        final class Quiet: CaptureSource, @unchecked Sendable {
            var now: CMTime { CMClock.hostTimeClock.time }
            func prepare() async throws -> CaptureFormat { CaptureFormat(videoSize: nil, hasAudio: true) }
            func start(onSample: @escaping @Sendable (CMSampleBuffer, CaptureTrack) -> Void, onEnd: @escaping @Sendable (CaptureEnd) -> Void) async throws {}
            func stop() async {}
        }
        let recorder = MediaModule.recorder
        recorder.notch = stage.model.context.notch
        await recorder.start(.voice, from: Quiet(), in: stage.folder)
        // The run loop of the test process renders a TimelineView without a pause, and the app does not. Thus this uses
        // the run loop of an app.
        func use(_ text: String) {
            let start = processorSeconds()
            let timer = Timer(timeInterval: 4, repeats: false) { _ in MainActor.assumeIsolated {
                NSApp.stop(nil)
                NSApp.postEvent(NSEvent.otherEvent(with: .applicationDefined, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil, subtype: 0, data1: 0, data2: 0)!, atStart: true)
            } }
            RunLoop.main.add(timer, forMode: .common)
            NSApp.run()
            say("recording, \(text): \(((processorSeconds() - start) / 4 * 10_000).rounded() / 100) %")
        }
        say("on a real screen: \(onScreen), \(stage.controller.panel.frame), process \(getpid())")
        try await stage.wait(1_000)
        use("panel never opened")
        stage.controller.open(fromKeyboard: false)
        #expect(stage.model.isShowing(try #require(stage.model.registry.tool(id: "voice-recorder"))))
        try await stage.wait(1_000)
        use("panel open at the recorder")
        stage.controller.close()
        try await stage.wait(1_000)
        use("panel closed, tool still in memory")
        stage.model.goHome()
        try await stage.wait(500)
        use("closed, home")
        await recorder.stop()
        #expect(stage.model.context.notch.activities.isEmpty)
    }

    @Test(.enabled(if: runs("controllersGoAway"))) func controllersGoAway() async throws {
        weak var lastModel: NotchModel?
        weak var lastController: NotchController?
        weak var lastPanel: NSPanel?
        let windows = NSApp?.windows.count ?? 0
        var sizes: [Double] = [], alive = 0
        for round in 0..<60 {
            do {
                let stage = try await Stage()
                let tool = stage.tools[round % stage.tools.count]
                stage.controller.open(fromKeyboard: false)
                stage.model.open(tool, input: .none)
                try await stage.wait(40)
                (lastModel, lastController, lastPanel) = (stage.model, stage.controller, stage.controller.panel)
                if round % 2 == 0 { stage.controller.close() }
                stage.end()
            }
            try await Task.sleep(for: .milliseconds(30))
            if lastController != nil { alive += 1 }
            if round % 10 == 9 { sizes.append(footprintMB()) }
        }
        try await Task.sleep(for: .seconds(2))
        say("60 controllers: alive just after \(alive), in the end controller \(lastController != nil) model \(lastModel != nil) panel \(lastPanel != nil), windows \(windows) -> \(NSApp.windows.count), MB \(sizes)")
        #expect(lastController == nil && lastModel == nil)
    }
}

