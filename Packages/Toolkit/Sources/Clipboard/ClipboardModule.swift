import AppKit
import Core
import SwiftUI

public enum ClipboardModule: ToolModule {
    /// `start` makes this, because it needs the shared context.
    @MainActor private(set) static var history: ClipboardHistory?

    public static var tools: [Tool] {
        [
            // The app never suggests this tool. The tool is for all earlier copies and not for the last copy.
            Tool(
                id: "clipboard-history", name: "Clipboard history", summary: "Find something you copied",
                symbol: "clipboard", category: .clipboard,
                keywords: ["copy", "paste", "copied", "pasteboard", "clips", "recent", "pinned"],
                makeView: { _ in AnyView(HistoryRoot()) }
            )
        ]
    }

    @MainActor public static func start(_ context: ToolkitContext) {
        guard history == nil else { return }
        let new = ClipboardHistory(
            files: HistoryFiles(folder: context.paths.support.appending(path: "clipboard", directoryHint: .isDirectory),
                                startsPaused: true),
            store: context.clipboard, board: SystemBoard(board: .general),
            frontApp: SourceApp(NSWorkspace.shared.frontmostApplication)
        )
        history = new
        new.startWatching()
        Task { await new.load() }
    }

    @MainActor public static func stop() {
        history?.stop()
        history = nil
    }

    /// macOS has no question for this permission. The user can only change it in System Settings.
    @MainActor public static var permissions: [Permission] {
        [
            Permission(
                id: "clipboard", name: "Clipboard", purpose: "For suggestions, the Paste button and clipboard history.", page: "Privacy_Pasteboard",
                state: { Pasteboard.access() == .allowed ? .on : .off }, request: {})
        ]
    }

    public static var settingsTitle: String { "Clipboard history" }
    @MainActor public static var settingsView: AnyView? { history.map { AnyView(HistorySettingsView(history: $0)) } }
}

private struct HistoryRoot: View {
    var body: some View {
        if let history = ClipboardModule.history {
            HistoryView(history: history)
        } else {
            ToolPage("Clipboard history") { EmptyState("The history is not running", detail: "Quit Notchery and open it again.") }
        }
    }
}
