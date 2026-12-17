import Foundation

/// The location of the files of the app. Only the user can read the folder.
public struct ToolkitPaths: Sendable {
    public let support: URL

    public init(support: URL) { self.support = support }

    public static var live: ToolkitPaths {
        ToolkitPaths(support: URL.applicationSupportDirectory.appending(path: "Notchery", directoryHint: .isDirectory))
    }

    /// The folder of a module. This makes the folder if necessary.
    public func folder(_ name: String) throws -> URL {
        let url = support.appending(path: name, directoryHint: .isDirectory)
        try Self.makePrivateFolder(url)
        return url
    }

    public static func makePrivateFolder(_ url: URL) throws {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
    }

    /// Writes the file atomically. The file never has permissions that are less strict than `mode`.
    public static func writePrivately(_ data: Data, to url: URL, mode: mode_t = 0o600) throws {
        let temporary = url.deletingLastPathComponent().appending(path: ".\(url.lastPathComponent).\(UUID().uuidString)")
        let descriptor = open(temporary.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
        guard descriptor >= 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        do {
            try handle.write(contentsOf: data)
            guard fchmod(descriptor, mode) == 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
            try handle.synchronize()
            try handle.close()
            guard rename(temporary.path, url.path) == 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
        } catch {
            unlink(temporary.path)
            throw error
        }
    }
}
