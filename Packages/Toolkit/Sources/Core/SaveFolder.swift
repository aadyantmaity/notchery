import AppKit
import SwiftUI

/// A folder that the user selected for new files. It also finds the folder after the user moves or renames it.
public struct SavedFolder: Codable, Sendable, Equatable {
    private let path: String
    /// A sandboxed app must have this to use the folder again after it restarts.
    private let bookmark: Data?

    public init(_ url: URL) {
        path = url.path
        bookmark = (try? url.bookmarkData(options: .withSecurityScope)) ?? (try? url.bookmarkData())
    }

    public var name: String { FileManager.default.displayName(atPath: path) }

    public static func == (a: Self, b: Self) -> Bool { a.path == b.path }

    /// Throws if the folder is gone. The app never uses a different folder without the knowledge of the user.
    /// This reads the disk, thus do not use it on the main thread.
    public func resolved() throws -> URL {
        for url in [found(), URL(filePath: path, directoryHint: .isDirectory)].compactMap(\.self) where Self.isUsable(url) { return url }
        throw Problem("The folder “\(URL(filePath: path).lastPathComponent)” is not available. Choose another folder to save in.")
    }

    private func found() -> URL? {
        guard let bookmark else { return nil }
        var isStale = false
        for options: URL.BookmarkResolutionOptions in [[.withSecurityScope, .withoutUI, .withoutMounting], [.withoutUI, .withoutMounting]] {
            guard let url = try? URL(resolvingBookmarkData: bookmark, options: options, bookmarkDataIsStale: &isStale) else { continue }
            // The access stays until the app quits, because a file can go to this folder at any time.
            _ = url.startAccessingSecurityScopedResource()
            return url
        }
        return nil
    }

    /// The bookmark also finds a folder in the Trash. A new file must not go there.
    private static func isUsable(_ url: URL) -> Bool {
        var isFolder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isFolder), isFolder.boolValue else { return false }
        return !url.pathComponents.contains { $0 == ".Trash" || $0 == ".Trashes" }
    }
}

/// The default folder for new files. Nil is the usual location, which is adjacent to the original.
@MainActor @Observable
public final class SaveLocation {
    public static let shared = SaveLocation()
    private static let key = "saveFolder"

    @ObservationIgnored private let defaults: UserDefaults
    public var folder: SavedFolder? {
        didSet { defaults.set(folder.flatMap { try? JSONEncoder().encode($0) }, forKey: Self.key) }
    }

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        folder = defaults.data(forKey: Self.key).flatMap { try? JSONDecoder().decode(SavedFolder.self, from: $0) }
    }
}

/// The dialog to select a folder.
@MainActor
public enum FolderDialog {
    public static func makePanel() -> NSOpenPanel {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.prompt = "Save Here"
        panel.message = "Choose a folder for new files"
        return panel
    }
}

/// Tells where the new files go. The button changes the folder for only the next work.
public struct SaveRow: View {
    @Environment(ToolkitContext.self) private var context
    @Binding private var once: SavedFolder?
    private let usual: String

    /// `usual` is the location without a selected folder, such as "in Music".
    public init(_ once: Binding<SavedFolder?>, usual: String) {
        _once = once
        self.usual = usual
    }

    public init(_ job: FileJob, usual: String) {
        self.init(Binding { job.folderOnce } set: { job.folderOnce = $0 }, usual: usual)
    }

    /// For tools that save in the folder of the original.
    public init(_ job: FileJob, originals: [URL]) { self.init(job, usual: Self.place(of: originals)) }

    /// The name of the folder where the new files go, such as "in Desktop".
    public static func place(of originals: [URL]) -> String {
        let folders = Set(originals.map { PastedImage.outputFolder(for: $0).standardizedFileURL.path })
        guard folders.count == 1, let folder = folders.first else { return "in the folder of each original" }
        return "in \(FileManager.default.displayName(atPath: folder))"
    }

    public var body: some View {
        HStack(spacing: 6) {
            Text(Self.text(once: once, location: SaveLocation.shared.folder, usual: usual))
                .font(Style.caption).foregroundStyle(Style.textSecondary).lineLimit(1).truncationMode(.middle)
                .frame(maxWidth: .infinity, alignment: .leading)
            if once == nil {
                Button("Choose folder…", action: choose).buttonStyle(.notchSecondary).help("Only for the next files")
            } else {
                Button("Undo") { once = nil }.buttonStyle(.notchSecondary).help("Use the usual folder")
            }
        }
        .padding(.leading, 6)
    }

    static func text(once: SavedFolder?, location: SavedFolder?, usual: String) -> String {
        if let once { return "Saves in \(once.name), this time only" }
        return location.map { "Saves in \($0.name)" } ?? "Saves \(usual)"
    }

    private func choose() {
        context.notch.show(FolderDialog.makePanel()) { if let url = $0.first { once = SavedFolder(url) } }
    }
}

/// The default folder, for the settings window.
public struct SaveLocationSetting: View {
    private let location: SaveLocation
    public init(_ location: SaveLocation = .shared) { self.location = location }

    public var body: some View {
        LabeledContent {
            HStack {
                if location.folder != nil { Button("Use Usual Place") { location.folder = nil } }
                Button("Choose…", action: choose)
            }
        } label: {
            Text("Save to")
            Text(location.folder?.name ?? "Same folder as the original. Recordings go to Music or Movies, QR codes to Downloads.")
        }
    }

    private func choose() {
        let panel = FolderDialog.makePanel()
        panel.begin { response in
            MainActor.assumeIsolated {
                if response == .OK, let url = panel.url { location.folder = SavedFolder(url) }
            }
        }
    }
}
