import AppKit
import Core

/// A copy of the clipboard at one moment. Other code can use it off the main thread.
struct Capture: Sendable, Equatable {
    enum Content: Sendable, Equatable {
        case text(String)
        case files([URL])
        case image(Data, type: String)
    }
    var content: Content
    var types: [String]
    var source: SourceApp?
    var date: Date
}

enum CaptureResult: Sendable, Equatable {
    case content(Capture.Content, types: [String])
    /// A password manager marked this content, or the source does not want other apps to keep it.
    case isPrivate
    /// The clipboard is empty, or the app cannot store its content.
    case nothing
    /// There was content, but macOS returned no data.
    case refused
}

/// The clipboard that the history reads. Tests use their own clipboard and never the real one.
@MainActor
protocol ClipboardBoard {
    var changeCount: Int { get }
    var access: ClipboardStore.Access { get }
    /// macOS did not ask the user yet. Thus the next read can show its question one time.
    var isUndecided: Bool { get }
    /// The names of the content types. This does not read the content.
    var types: [String] { get }
    func read() -> CaptureResult
    func write(_ content: Capture.Content)
}

struct SystemBoard: ClipboardBoard {
    let board: NSPasteboard

    var changeCount: Int { board.changeCount }
    var access: ClipboardStore.Access { Pasteboard.access(board) }
    var isUndecided: Bool { board.accessBehavior == .default }
    var types: [String] { (board.types ?? []).map(\.rawValue) }

    func read() -> CaptureResult {
        let types = types
        guard !Pasteboard.isPrivate(board), !HistoryRules.isPrivate(types) else { return .isPrivate }
        let content = readContent(types)
        // Some apps add the marker a short time after the content.
        guard !HistoryRules.isPrivate(self.types) else { return .isPrivate }
        if let content { return .content(content, types: types) }
        let readable = Pasteboard.imageTypes + ["public.utf8-plain-text", "public.file-url", "public.url"]
        return types.contains(where: readable.contains) ? .refused : .nothing
    }

    private func readContent(_ types: [String]) -> Capture.Content? {
        let input = Pasteboard.read(board)
        if case .files(let urls) = input {
            // Finder can supply file references as numbers. These stop when the user removes the disk.
            return .files(urls.map { ($0 as NSURL).filePathURL ?? $0 })
        }
        let address = types.contains("public.url") ? board.string(forType: .URL) : nil
        if let image = Pasteboard.image(board) { return .image(image.data, type: image.type) }
        return (input.text ?? address).flatMap { $0.isEmpty ? nil : .text($0) }
    }

    func write(_ content: Capture.Content) {
        switch content {
        case .text(let text): Pasteboard.copy(text, to: board)
        case .files(let urls):
            board.clearContents()
            board.writeObjects(urls.map { $0 as NSURL })
        case .image(let data, let type):
            board.clearContents()
            board.setData(data, forType: .init(type))
        }
    }
}

/// The apps that were in front recently. Some password managers hide first and copy a moment later. Thus the
/// exclusion of an app continues for some seconds after it leaves.
struct FrontApps {
    static let memory: TimeInterval = 4
    private(set) var current: SourceApp?
    private var past: [(app: SourceApp, leftAt: Date)] = []

    init(current: SourceApp? = nil) { self.current = current }

    mutating func activate(_ app: SourceApp?, at now: Date) {
        guard app != current else { return }
        past.removeAll { now.timeIntervalSince($0.leftAt) > Self.memory }
        if let current { past.append((current, now)) }
        current = app
    }

    func recent(at now: Date) -> [SourceApp] {
        (current.map { [$0] } ?? []) + past.filter { now.timeIntervalSince($0.leftAt) <= Self.memory }.map(\.app)
    }
}

extension SourceApp {
    init?(_ app: NSRunningApplication?) {
        guard let app, let id = app.bundleIdentifier else { return nil }
        self.init(bundleID: id, name: app.localizedName ?? id)
    }
}
