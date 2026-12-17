import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Images from the clipboard that are not files, such as screenshots. The tools work on files. Thus the app puts such
/// an image in a temporary file.
public enum PastedImage {
    /// Only the user can read this folder. The app empties it when it starts and when it quits.
    static let folder = URL.temporaryDirectory.appending(path: "io.github.aadyantmaity.notchery.pasted", directoryHint: .isDirectory)

    /// The last image. If the clipboard did not change, the app uses the same file again.
    @MainActor private static var last: (board: NSPasteboard.Name, count: Int, file: URL)?
    /// Files that a tool got. The tool can need them until the app quits, or for one day.
    @MainActor private static var used: Set<URL> = []

    @MainActor public static func markAsUsed(_ files: [URL]) { used.formUnion(files.filter(contains)) }

    @MainActor static func isOld(for board: NSPasteboard) -> Bool {
        last.map { $0.board == board.name && $0.count != board.changeCount } ?? false
    }

    /// Deletes the last file, if no tool got it. For private content, it always deletes the file.
    @MainActor public static func forget(evenIfUsed: Bool = false) {
        guard let file = last?.file else { return }
        last = nil
        if evenIfUsed || !used.contains(file) { try? FileManager.default.removeItem(at: file) }
    }

    private static func removeOld(now: Date) {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.creationDateKey])) ?? []
        for file in files {
            let made = (try? file.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? now
            if now.timeIntervalSince(made) > 86_400 { try? FileManager.default.removeItem(at: file) }
        }
    }

    public static func contains(_ file: URL) -> Bool {
        file.deletingLastPathComponent().resolvingSymlinksInPath().path == folder.resolvingSymlinksInPath().path
    }

    /// The folder for new files. A pasted image has no original that the user can find, thus its results go to Downloads.
    public static func outputFolder(for original: URL) -> URL {
        contains(original) ? .downloadsDirectory : original.deletingLastPathComponent()
    }

    public static func removeAll() { try? FileManager.default.removeItem(at: folder) }

    @MainActor static func file(from board: NSPasteboard, now: Date = .now) -> URL? {
        if let last, last.board == board.name, last.count == board.changeCount,
           FileManager.default.fileExists(atPath: last.file.path) { return last.file }
        forget()
        removeOld(now: now)
        let count = board.changeCount
        guard let image = Pasteboard.image(board), !Pasteboard.isPrivate(board), board.changeCount == count,
              let file = try? save(image.data, type: image.type, now: now) else { return nil }
        last = (board.name, count, file)
        return file
    }

    private static func save(_ data: Data, type: String, now: Date) throws -> URL {
        try ToolkitPaths.makePrivateFolder(folder)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
        let name = "Pasted image \(formatter.string(from: now))"
        let ext = UTType(type)?.preferredFilenameExtension ?? "png"
        var file = folder.appending(path: "\(name).\(ext)")
        var number = 2
        while FileManager.default.fileExists(atPath: file.path) {
            file = folder.appending(path: "\(name) \(number).\(ext)")
            number += 1
        }
        // This file is temporary. Thus the app does not wait until the data is physically on the disk.
        guard FileManager.default.createFile(atPath: file.path, contents: data, attributes: [.posixPermissions: 0o600]) else {
            throw CocoaError(.fileWriteUnknown)
        }
        return file
    }
}

/// The file areas on one panel that accept a paste. Each panel has its own.
@MainActor
public final class PasteTargets {
    private var targets: [(id: UUID, accept: ([URL]) -> Bool)] = []

    public init() {}

    /// The newest area gets the files. Returns false if no area accepts them.
    public func paste(_ files: [URL]) -> Bool { targets.last?.accept(files) ?? false }

    func add(_ id: UUID, accept: @escaping ([URL]) -> Bool) {
        remove(id)
        targets.append((id, accept))
    }

    func remove(_ id: UUID) { targets.removeAll { $0.id == id } }
}

private struct PasteTargetsKey: EnvironmentKey {
    static let defaultValue: PasteTargets? = nil
}

public extension EnvironmentValues {
    var pasteTargets: PasteTargets? {
        get { self[PasteTargetsKey.self] }
        set { self[PasteTargetsKey.self] = newValue }
    }
}
