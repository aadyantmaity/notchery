import Foundation
import Observation
import Synchronization

/// Runs one file task at a time for a tool view. It supplies progress, cancel and errors.
/// When the view goes away, the task stops, because the user could not see its result.
@MainActor @Observable
public final class FileJob {
    public enum State: Equatable, Sendable {
        case idle
        case running(progress: Double)
        case finished([URL])
        case failed(String)
        case cancelled
    }

    public private(set) var state: State = .idle
    /// The folder for only the next work. It has priority over the default folder.
    public var folderOnce: SavedFolder?
    @ObservationIgnored private let location: SaveLocation
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var runID = 0

    /// The jobs that run now, in all tools. The panel keeps its tool while this is not empty.
    private(set) static var active: Set<ObjectIdentifier> = []
    public static var isAnyRunning: Bool { !active.isEmpty }
    /// The time when the last work ended.
    public private(set) static var lastEnd: ContinuousClock.Instant?

    public init(location: SaveLocation = .shared) { self.location = location }

    isolated deinit {
        task?.cancel()
        Self.active.remove(ObjectIdentifier(self))
    }

    public var isRunning: Bool { if case .running = state { true } else { false } }

    /// Cancels the current task. `work` runs off the main thread and returns the new files.
    /// After a cancel or a failure, the completed files stay.
    public func run(_ work: @escaping @Sendable (FileJobContext) async throws -> [URL]) {
        task?.cancel()
        runID += 1
        let id = runID
        state = .running(progress: 0)
        Self.active.insert(ObjectIdentifier(self))
        let folder = folderOnce ?? location.folder
        folderOnce = nil
        let context = FileJobContext(folder: folder) { [weak self] progress in
            Task { @MainActor in self?.report(progress, id: id) }
        }
        task = Task.detached { [weak self] in
            let result: State
            do {
                let files = try await work(context)
                result = .finished(files)
            } catch is CancellationError {
                result = .cancelled
            } catch {
                result = Task.isCancelled ? .cancelled : .failed(error.localizedDescription)
            }
            await self?.finish(result, id: id)
        }
    }

    public func cancel() { task?.cancel() }

    public func reset() {
        task?.cancel()
        runID += 1
        Self.active.remove(ObjectIdentifier(self))
        state = .idle
    }

    private func report(_ progress: Double, id: Int) {
        guard id == runID, isRunning else { return }
        state = .running(progress: min(max(progress, 0), 1))
    }

    private func finish(_ result: State, id: Int) {
        guard id == runID else { return }
        Self.active.remove(ObjectIdentifier(self))
        Self.lastEnd = .now
        state = result
        task = nil
    }
}

public struct FileJobContext: Sendable {
    private let onProgress: @Sendable (Double) -> Void
    private let lastReported = LastProgress()
    /// The folder that the user selected. Nil is the usual location.
    public let folder: SavedFolder?

    public init(folder: SavedFolder? = nil, onProgress: @escaping @Sendable (Double) -> Void = { _ in }) {
        self.folder = folder
        self.onProgress = onProgress
    }

    /// A value from 0 to 1. Frequent calls use little processor time.
    public func report(_ progress: Double) {
        if lastReported.shouldReport(progress) { onProgress(progress) }
    }

    public func checkCancelled() throws { try Task.checkCancellation() }

    /// Makes a new file adjacent to `original`, such as "Photo compressed.jpg". For a pasted image, it uses Downloads.
    /// If the user selected a folder, the file goes there.
    /// `body` writes to a temporary file. This moves the file to its final location only if `body` is successful.
    /// It never replaces a file. If the name is in use, it adds a number to the name.
    public func write(
        nextTo original: URL, suffix: String = "", extension ext: String? = nil,
        body: (URL) async throws -> Void
    ) async throws -> URL {
        // A name has a maximum of 255 bytes. This keeps space for the suffix, the extension and a number.
        let space = 230 - suffix.utf8.count - (ext ?? original.pathExtension).utf8.count
        var stem = original.deletingPathExtension().lastPathComponent
        while stem.utf8.count > max(space, 1), stem.count > 1 { stem.removeLast() }
        return try await write(
            in: folder?.resolved() ?? PastedImage.outputFolder(for: original),
            name: suffix.isEmpty ? stem : "\(stem) \(suffix)",
            extension: ext ?? original.pathExtension,
            body: body
        )
    }

    /// The same function for a file without an original, such as a recording.
    public func write(
        in folder: URL, name: String, extension ext: String,
        body: (URL) async throws -> Void
    ) async throws -> URL {
        let temporaryFolder: URL
        do {
            temporaryFolder = try FileManager.default.url(
                for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: folder, create: true)
        } catch { throw Problem.saving(error) }
        defer { try? FileManager.default.removeItem(at: temporaryFolder) }
        let fileName = ext.isEmpty ? name : "\(name).\(ext)"
        let temporary = temporaryFolder.appending(path: fileName)
        do {
            try await body(temporary)
            try Task.checkCancellation()
            return try Self.moveWithoutReplacing(temporary, to: folder, name: name, extension: ext)
        } catch { throw Problem.saving(error) }
    }

    static func moveWithoutReplacing(_ source: URL, to folder: URL, name: String, extension ext: String) throws -> URL {
        for number in 1...10_000 {
            let stem = number == 1 ? name : "\(name) \(number)"
            let target = folder.appending(path: ext.isEmpty ? stem : "\(stem).\(ext)")
            if renamex_np(source.path, target.path, UInt32(RENAME_EXCL)) == 0 { return target }
            switch errno {
            case EEXIST: continue
            case ENOTSUP, EINVAL, EXDEV:
                // Some external and network drives cannot do an exclusive rename. An empty file reserves the name first.
                let descriptor = open(target.path, O_WRONLY | O_CREAT | O_EXCL, 0o644)
                guard descriptor >= 0 else {
                    if errno == EEXIST { continue }
                    throw POSIXError(.init(rawValue: errno) ?? .EIO)
                }
                Darwin.close(descriptor)
                // A rename is not possible between disks. Then this copies the data into the reserved file.
                if rename(source.path, target.path) == 0 || copyfile(source.path, target.path, nil, copyfile_flags_t(COPYFILE_DATA)) == 0 {
                    return target
                }
                let code = errno
                unlink(target.path)
                throw POSIXError(.init(rawValue: code) ?? .EIO)
            case let code: throw POSIXError(.init(rawValue: code) ?? .EIO)
            }
        }
        throw CocoaError(.fileWriteFileExists)
    }
}

private final class LastProgress: Sendable {
    private let value = Mutex(-1.0)
    func shouldReport(_ progress: Double) -> Bool {
        value.withLock { last in
            guard abs(progress - last) >= 0.005 || progress >= 1 else { return false }
            last = progress
            return true
        }
    }
}
