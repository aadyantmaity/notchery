@preconcurrency import AVFoundation
import Core
import Observation

/// Runs one recording at a time. The module owns it, not a view. Thus it continues when the panel closes.
@MainActor @Observable
final class Recorder {
    enum Phase: Equatable {
        case idle
        /// Waits for the permission, or for the start of the microphone or the screen.
        case starting(RecordingKind)
        case recording(RecordingKind, since: Date)
        case saving(RecordingKind)

        var kind: RecordingKind? {
            switch self {
            case .idle: nil
            case .starting(let kind), .recording(let kind, _), .saving(let kind): kind
            }
        }
    }

    enum Outcome: Equatable {
        /// `note` gives the reason for the end, if the user did not end the recording here.
        case saved(URL, note: String?)
        case failed(String, page: PrivacyPage?)
    }

    static let activityID = "recording"
    /// Stops while there is sufficient space to complete the file.
    nonisolated static let minimumFreeSpace: Int64 = 200_000_000

    private(set) var phase = Phase.idle { didSet { if phase != oldValue { phaseChanged() } } }
    private(set) var outcomes: [RecordingKind: Outcome] = [:]

    @ObservationIgnored var notch: NotchStore?
    /// The recorder calls this when `phase` changes. It shows the stop button in the menu bar.
    @ObservationIgnored var onPhaseChange: ((Phase) -> Void)?
    @ObservationIgnored private let clock: () -> Date
    @ObservationIgnored private let freeSpace: @Sendable (URL) -> Int64?
    @ObservationIgnored private var source: (any CaptureSource)?
    @ObservationIgnored private var file: RecordingFile?
    @ObservationIgnored private var place: FilePlace?
    @ObservationIgnored private var isCheckingDisk = false
    @ObservationIgnored private var ticking: Task<Void, Never>?
    @ObservationIgnored private var awake: (any NSObjectProtocol)?
    @ObservationIgnored private var runID = 0
    @ObservationIgnored private var endNote: String?

    init(clock: @escaping () -> Date = { .now }, freeSpace: @escaping @Sendable (URL) -> Int64? = Recorder.freeSpace) {
        self.clock = clock
        self.freeSpace = freeSpace
    }

    var isBusy: Bool { phase != .idle }
    private(set) var hasAudio = false
    /// The current sound level, from 0 to 1.
    var level: Float { file?.level ?? 0 }

    func elapsed(at date: Date) -> Int {
        guard case .recording(_, let since) = phase else { return 0 }
        return max(Int(date.timeIntervalSince(since)), 0)
    }

    nonisolated static func freeSpace(at folder: URL) -> Int64? {
        try? folder.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage
    }

    /// "Voice recording 2026-12-16 at 14.03.22", with a number if this name is in use.
    nonisolated static func newFile(_ kind: RecordingKind, in folder: URL, at date: Date) -> URL {
        let parts = Calendar(identifier: .gregorian).dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        let name = kind.fileName + String(
            format: " %04d-%02d-%02d at %02d.%02d.%02d", parts.year!, parts.month!, parts.day!, parts.hour!, parts.minute!, parts.second!)
        var number = 1
        while true {
            let url = folder.appending(path: (number == 1 ? name : "\(name) \(number)") + "." + kind.fileExtension)
            if !FileManager.default.fileExists(atPath: url.path) { return url }
            number += 1
        }
    }

    func dismiss(_ kind: RecordingKind) { outcomes[kind] = nil }
    func fail(_ kind: RecordingKind, _ problem: CaptureProblem) { outcomes[kind] = .failed(problem.message, page: problem.page) }

    // MARK: Start

    /// This runs off the main thread, because a network disk can be slow.
    @concurrent nonisolated private static func resolve(_ folder: SavedFolder?) async throws -> URL? { try folder?.resolved() }

    /// Does nothing if a recording is in progress.
    /// `chosen` has priority over `folder`.
    func start(_ kind: RecordingKind, from source: any CaptureSource, in folder: URL? = nil, chosen: SavedFolder? = nil) async {
        guard phase == .idle else { return }
        runID += 1
        let id = runID
        outcomes[kind] = nil
        endNote = nil
        phase = .starting(kind)
        do {
            let format = try await source.prepare()
            // The user cancelled while macOS asked for the permission.
            guard id == runID else { return }
            hasAudio = format.hasAudio
            let folder = try await Self.resolve(chosen) ?? folder ?? kind.folder
            guard id == runID else { return }
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            if let free = freeSpace(folder), free < Self.minimumFreeSpace {
                throw CaptureProblem(message: "The disk is almost full. Make some room before recording.")
            }
            place = nil
            let file = try RecordingFile(url: Self.newFile(kind, in: folder, at: clock()), format: format, kind: kind, startedAt: source.now) { [weak self] in
                Task { @MainActor in await self?.finish(id: id) }
            }
            self.file = file
            self.source = source
            place = FilePlace(file.url)
            try await source.start { sample, track in
                file.append(sample, track)
            } onEnd: { [weak self] end in
                Task { @MainActor in
                    if case .failed(let message) = end { self?.endNote = message }
                    await self?.finish(id: id)
                }
            }
            guard id == runID else { await source.stop(); return }
            // The recording ended during its start. A second stop causes no problem.
            guard case .starting = phase else { await source.stop(); return }
            phase = .recording(kind, since: clock())
        } catch {
            guard id == runID else { return }
            runID += 1
            if let file { await withCheckedContinuation { done in file.finish(at: source.now) { _ in done.resume() } } }
            file = nil
            self.source = nil
            let problem = error as? CaptureProblem ?? CaptureProblem(message: "The recording could not start. \(Problem.saving(error).localizedDescription)")
            outcomes[kind] = .failed(problem.message, page: problem.page)
            phase = .idle
        }
    }

    // MARK: Stop

    /// Also cancels a recording that did not start yet.
    func stop() async { await finish(id: runID) }

    private func finish(id: Int) async {
        guard id == runID, let kind = phase.kind else { return }
        if case .saving = phase { return }
        guard let file, let source else {
            // This waits for the permission.
            runID += 1
            phase = .idle
            return
        }
        let end = source.now
        phase = .saving(kind)
        let ending = await withCheckedContinuation { done in file.finish(at: end) { done.resume(returning: $0) } }
        await stop(source)
        let outcome = await outcome(ending)
        guard id == runID else { return }
        runID += 1
        self.file = nil
        self.source = nil
        outcomes[kind] = outcome
        phase = .idle
    }

    @concurrent private static func read(
        _ freeSpace: @escaping @Sendable (URL) -> Int64?, at folder: URL, _ place: FilePlace?
    ) async -> (free: Int64?, isFileGone: Bool) {
        (freeSpace(folder), place.map { $0.current == nil } ?? false)
    }

    /// Some devices never answer. The file is complete, thus the recorder does not wait longer.
    private func stop(_ source: any CaptureSource) async {
        let (answers, answer) = AsyncStream<Void>.makeStream()
        Task { await source.stop(); answer.yield() }
        let limit = Task { try? await Task.sleep(for: Self.stopLimit); answer.yield() }
        for await _ in answers { break }
        limit.cancel()
    }
    static let stopLimit = Duration.seconds(3)

    private func outcome(_ ending: RecordingFile.Ending) async -> Outcome {
        switch ending {
        case .saved(let url):
            guard let url = place == nil ? url : place?.current else {
                return .failed("The file was deleted during the recording, so nothing was saved.", page: nil)
            }
            return .saved(url, note: endNote)
        case .empty: return .failed([endNote, "Nothing was recorded."].compactMap(\.self).joined(separator: " "), page: nil)
        case .broken(let original, let message):
            let url = place?.current ?? original
            guard let seconds = try? await AVURLAsset(url: url).load(.duration).seconds, seconds > 0 else {
                let size = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? Int
                guard let size, size > 0 else { return .failed("\(message) The recording could not be saved.", page: nil) }
                // Never delete this file. The disk can be slow or disconnected, and a repair tool can possibly read it.
                return .failed("\(message) The file \(url.lastPathComponent) stays, but it may not play.", page: nil)
            }
            return .saved(url, note: "\(message) The first \(MediaTime.clock(Int(seconds))) was saved.")
        }
    }

    /// For when the app quits. It returns when the file is complete.
    func stopNow() {
        guard let file, let source, let kind = phase.kind else { return }
        runID += 1
        file.finish(at: source.now) { _ in }
        // None of this work uses the main thread. Thus it is safe to wait here.
        file.waitUntilFinished(timeout: 10)
        self.file = nil
        self.source = nil
        outcomes[kind] = .saved(place?.current ?? file.url, note: nil)
        phase = .idle
    }

    // MARK: While recording

    private func phaseChanged() {
        onPhaseChange?(phase)
        if case .recording(let kind, _) = phase {
            // Without this, the Mac could go to sleep. macOS could also make the app slow, because it has no window
            // in front.
            var options: ProcessInfo.ActivityOptions = [.userInitiated, .idleSystemSleepDisabled]
            if kind == .screen { options.insert(.idleDisplaySleepDisabled) }
            awake = ProcessInfo.processInfo.beginActivity(options: options, reason: kind.label)
            tick()
            ticking = Task { [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(1), tolerance: .milliseconds(50))
                    guard !Task.isCancelled, let self else { return }
                    self.tick()
                }
            }
        } else {
            ticking?.cancel()
            ticking = nil
            if let awake { ProcessInfo.processInfo.endActivity(awake) }
            awake = nil
            notch?.hide(id: Self.activityID)
        }
    }

    /// One time each second.
    func tick() {
        guard case .recording(let kind, _) = phase, let file, let source else { return }
        file.keepAlive(at: source.now)
        notch?.show(NotchActivity(
            id: Self.activityID, icon: .symbol("record.circle.fill"), tint: .red,
            text: MediaTime.short(elapsed(at: clock())), label: kind.label, priority: 100,
            toolID: kind == .screen ? "screen-recorder" : "voice-recorder"))
        // A slow disk must not stop the panel. A new check waits until the last one is complete.
        guard !isCheckingDisk else { return }
        isCheckingDisk = true
        let (folder, freeSpace, place, id) = (file.url.deletingLastPathComponent(), freeSpace, place, runID)
        Task {
            let disk = await Self.read(freeSpace, at: folder, place)
            isCheckingDisk = false
            guard id == runID else { return }
            if disk.isFileGone { await stop(); return }
            guard let free = disk.free, free < Self.minimumFreeSpace else { return }
            endNote = "Stopped because the disk is almost full."
            await stop()
        }
    }
}

/// Follows a file that the user moves or renames.
final class FilePlace: Sendable {
    private let descriptor: Int32

    init?(_ url: URL) {
        descriptor = open(url.path, O_EVTONLY)
        guard descriptor >= 0 else { return nil }
    }

    deinit { close(descriptor) }

    /// Nil if the file is deleted.
    var current: URL? {
        var path = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        var mine = stat(), found = stat()
        guard fcntl(descriptor, F_GETPATH, &path) == 0, fstat(descriptor, &mine) == 0, mine.st_nlink > 0,
              stat(path, &found) == 0, found.st_ino == mine.st_ino, found.st_dev == mine.st_dev else { return nil }
        return URL(filePath: path.withUnsafeBufferPointer { String(cString: $0.baseAddress!) })
    }
}
