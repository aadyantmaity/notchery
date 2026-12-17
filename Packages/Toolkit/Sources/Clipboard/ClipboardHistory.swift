import AppKit
import Core
import Observation

/// The history in memory, and the monitor that adds items to it.
@MainActor @Observable
final class ClipboardHistory {
    /// This interval is short enough to have a copy ready when the panel opens. The large tolerance lets macOS do
    /// this together with other work.
    static let interval: TimeInterval = 1
    static let tolerance: TimeInterval = 0.5

    /// The newest item is first.
    private(set) var items: [ClipboardItem] = []
    private(set) var settings = HistorySettings()
    private(set) var isLoaded = false
    /// Tells if macOS lets the history read the clipboard automatically.
    private(set) var access: ClipboardStore.Access = .allowed
    /// Information for the user, for example that a copy was too large.
    private(set) var problem: String?

    /// The app saves nothing, and there is nothing to show.
    var isOff: Bool { isLoaded && settings.isPaused && items.isEmpty }

    let files: HistoryFiles
    @ObservationIgnored private let board: any ClipboardBoard
    @ObservationIgnored private let store: ClipboardStore
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private var front: FrontApps
    /// The history has its own count, because the app changes the count in `ClipboardStore` when the panel opens.
    @ObservationIgnored private var seenCount: Int
    /// The last recorded item. The app examines it again to find a marker that came late.
    @ObservationIgnored private var unconfirmed: (count: Int, digest: String?)?
    @ObservationIgnored private var unconfirmedSince = Date.distantPast
    /// The time in which the app looks for a late marker.
    static let confirmTime: TimeInterval = 10
    /// macOS returned no data, although it did not ask the user. A second read could show its question again.
    @ObservationIgnored private var wasRefused = false
    /// If the user clears the history, copies that are not ready yet must not show later.
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var recording: Task<Void, Never>?
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var expiryTimer: Timer?
    @ObservationIgnored private var observers: [any NSObjectProtocol] = []
    @ObservationIgnored private var isAsleep = false
    @ObservationIgnored private var hasStarted = false

    init(files: HistoryFiles, store: ClipboardStore, board: any ClipboardBoard, frontApp: SourceApp? = nil,
         now: @escaping () -> Date = { .now }) {
        self.files = files
        self.store = store
        self.board = board
        self.now = now
        front = FrontApps(current: frontApp)
        // The app does not record a copy from before it started, because its source app is unknown.
        seenCount = board.changeCount
    }

    // MARK: Start and stop

    func load() async {
        do {
            let loaded = try await files.load()
            settings = loaded.settings
            items = loaded.items
            if loaded.settingsAreDamaged {
                problem = "The clipboard settings were damaged and have been reset. Check the excluded apps, then resume."
            } else if loaded.damaged > 0 {
                problem = loaded.damaged == 1 ? "1 saved item was damaged and has been removed."
                    : "\(loaded.damaged) saved items were damaged and have been removed."
            }
            isLoaded = true
            removeExpired()
        } catch {
            problem = "The history could not be opened, so nothing is saved. \(error.localizedDescription)"
        }
        refreshAccess()
        updateTimer()
    }

    /// Follows the front app and the display. It examines the clipboard if the history is not in pause.
    func startWatching() {
        hasStarted = true
        let center = NSWorkspace.shared.notificationCenter
        func observe(_ name: Notification.Name, _ action: @escaping @MainActor @Sendable (ClipboardHistory, SourceApp?) -> Void) {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                let app = SourceApp(note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)
                MainActor.assumeIsolated { if let self { action(self, app) } }
            })
        }
        observe(NSWorkspace.didActivateApplicationNotification) { $0.frontAppChanged(to: $1) }
        observe(NSWorkspace.screensDidSleepNotification) { history, _ in history.isAsleep = true; history.updateTimer() }
        observe(NSWorkspace.screensDidWakeNotification) { history, _ in history.isAsleep = false; history.updateTimer() }
        let expiry = Timer(timeInterval: 3_600, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.removeExpired() } }
        expiry.tolerance = 600
        RunLoop.main.add(expiry, forMode: .common)
        expiryTimer = expiry
        updateTimer()
    }

    func stop() {
        hasStarted = false
        timer?.invalidate()
        expiryTimer?.invalidate()
        timer = nil
        expiryTimer = nil
        observers.forEach(NSWorkspace.shared.notificationCenter.removeObserver)
        observers = []
        files.flush()
    }

    var isWatching: Bool { timer != nil }

    private func updateTimer() {
        let shouldWatch = isLoaded && !settings.isPaused && !isAsleep && hasStarted
        if !shouldWatch {
            timer?.invalidate()
            timer = nil
        } else if timer == nil {
            let new = Timer(timeInterval: Self.interval, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.check() } }
            new.tolerance = Self.tolerance
            RunLoop.main.add(new, forMode: .common)
            timer = new
        }
    }

    // MARK: Watching

    /// All copies before this moment belong to the app that leaves.
    func frontAppChanged(to app: SourceApp?) {
        check()
        front.activate(app, at: now())
    }

    /// Without a new copy, this only reads one number.
    func check() {
        guard isLoaded, !settings.isPaused else { return }
        let count = board.changeCount
        guard count != seenCount else { confirm(count); return }
        seenCount = count
        unconfirmed = nil
        refreshAccess()
        guard access == .allowed else { return }
        guard !settings.excludes(front.recent(at: now())) else {
            // The copy is also not for suggestions, because the app would put an image in a file.
            feed(nil, count: count)
            return
        }
        record(count: count)
    }

    /// For the button, when macOS asks each time. This can show the question, because the user asked for the read.
    func saveCurrentCopy() {
        let count = board.changeCount
        seenCount = count
        unconfirmed = nil
        let result = record(count: count)
        refreshAccess()
        switch result {
        case .content: break
        case .isPrivate: problem = "The last copy is marked private, so it is not saved."
        case .nothing: problem = "There is nothing on the clipboard that can be saved."
        case .refused: problem = "macOS did not let Notchery read the clipboard."
        }
    }

    @discardableResult
    private func record(count: Int) -> CaptureResult {
        let mightAsk = board.isUndecided
        let result = board.read()
        // The clipboard changed during the read, thus this data can be a mixture. The next check finds the new
        // content.
        guard board.changeCount == count else { return .nothing }
        switch result {
        case .content(let content, let types):
            wasRefused = false
            feed(content, count: count)
            unconfirmed = (count, nil)
            unconfirmedSince = now()
            add(Capture(content: content, types: types, source: front.current, date: now()), count: count)
        case .isPrivate, .nothing:
            feed(nil, count: count)
        case .refused:
            if mightAsk { wasRefused = true; refreshAccess() }
        }
        return result
    }

    /// Examines the type names again for late markers. It does not read the content.
    private func confirm(_ count: Int) {
        guard let last = unconfirmed, last.count == count, let digest = last.digest else { return }
        guard HistoryRules.isPrivate(board.types) else {
            if now().timeIntervalSince(unconfirmedSince) > Self.confirmTime { unconfirmed = nil }
            return
        }
        unconfirmed = nil
        PastedImage.forget(evenIfUsed: true)
        feed(nil, count: count)
        remove(Set(items.filter { $0.digest == digest }.map(\.id)))
    }

    private func feed(_ content: Capture.Content?, count: Int) {
        store.current = switch content {
        case .text(let text): .text(text)
        case .files(let urls): .files(urls)
        case .image, nil: .none
        }
        // Tools need an image as a file. The app makes that file only when the panel opens, thus it must read the image
        // again.
        if case .image = content { store.changeCount = -1 } else { store.changeCount = count }
    }

    /// Never reads the clipboard.
    func refreshAccess() {
        if !board.isUndecided { wasRefused = false }
        let new = wasRefused ? .asks : board.access
        if access != new { access = new }
        if store.access != new { store.access = new }
    }

    // MARK: Changing

    private func add(_ capture: Capture, count: Int) {
        let previous = recording
        let generation = generation
        recording = Task {
            await previous?.value
            let result = await files.prepare(capture)
            guard generation == self.generation else { return }
            switch result {
            case .success(let prepared):
                insert(prepared)
                if unconfirmed?.count == count { unconfirmed = (count, prepared.item.digest) }
                if problem != nil { problem = nil }
            case .failure(.tooLarge(let bytes, let limit)):
                problem = "The last copy was not saved. It is \(Self.size(bytes)), and the limit is \(Self.size(limit))."
            case .failure(.tooManyFiles):
                problem = "The last copy was not saved. The limit is \(HistoryRules.maximumFiles) files at a time."
            case .failure(.unreadableImage):
                problem = "The last copy was not saved, because the image could not be read."
            }
        }
    }

    /// Waits until all earlier copies are in the list and on the disk.
    func settle() async {
        await recording?.value
        files.flush()
    }

    private func insert(_ prepared: HistoryFiles.Prepared) {
        if let index = items.firstIndex(where: { $0.digest == prepared.item.digest }) {
            items[index].source = prepared.item.source
            touch(at: index, date: prepared.item.copiedAt)
        } else {
            items.insert(prepared.item, at: 0)
            items = HistoryRules.sorted(items)
            files.save(prepared) { [weak self] message in
                self?.items.removeAll { $0.id == prepared.item.id }
                self?.problem = "The last copy could not be saved. \(message)"
            }
        }
        removeExpired()
    }

    private func touch(at index: Int, date: Date) {
        items[index].copiedAt = date
        write(items[index])
        items = HistoryRules.sorted(items)
    }

    private func write(_ item: ClipboardItem) {
        files.update(item) { [weak self] in self?.problem = "The change could not be saved. \($0)" }
    }

    func removeExpired() { remove(HistoryRules.expired(items, settings: settings, now: now())) }

    private func remove(_ ids: Set<UUID>) {
        guard !ids.isEmpty else { return }
        items.removeAll { ids.contains($0.id) }
        files.delete(ids) { [weak self] in self?.problem = "Some items could not be deleted from the disk. \($0)" }
    }

    func delete(_ id: ClipboardItem.ID) { remove([id]) }

    func clear(includingPinned: Bool) {
        generation += 1
        remove(Set(items.filter { includingPinned || !$0.isPinned }.map(\.id)))
    }

    func togglePin(_ id: ClipboardItem.ID) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        guard items[index].isPinned || HistoryRules.canPin(items[index], in: items) else {
            problem = "Pinned items can use up to \(Self.size(HistoryRules.maximumTotalBytes)). Unpin something large first."
            return
        }
        items[index].isPinned.toggle()
        write(items[index])
        // An item without a pin can already be over the limits.
        removeExpired()
    }

    func dismissProblem() { problem = nil }

    /// Puts the item on the clipboard again. If the item is gone, it returns false and puts the reason in `problem`.
    func copy(_ id: ClipboardItem.ID) async -> Bool {
        guard let item = items.first(where: { $0.id == id }) else { return false }
        let content: Capture.Content
        switch item.kind {
        case .text, .link:
            guard let text = await files.fullText(item) else { return fail("The saved text is missing or damaged.") }
            content = .text(text)
        case .image:
            guard let data = await files.payload(item), let type = item.imageType else {
                return fail("The saved image is missing or damaged.")
            }
            content = .image(data, type: type)
        case .files:
            let urls = await Self.existing(item.paths)
            guard urls.count == item.paths.count else {
                return fail(item.paths.count == 1 ? "The file was moved or deleted."
                    : "\(item.paths.count - urls.count) of \(item.paths.count) files were moved or deleted.")
            }
            content = .files(urls)
        }
        // Records a very recent copy first, before this item replaces it.
        check()
        board.write(content)
        // The history knows this count. Thus the next check ignores it.
        seenCount = board.changeCount
        unconfirmed = nil
        feed(content, count: seenCount)
        if let index = items.firstIndex(where: { $0.id == id }) { touch(at: index, date: now()) }
        problem = nil
        return true
    }

    private func fail(_ message: String) -> Bool {
        problem = message
        return false
    }

    @concurrent private static func existing(_ paths: [String]) async -> [URL] {
        paths.filter { FileManager.default.fileExists(atPath: $0) }.map { URL(filePath: $0) }
    }

    nonisolated static func size(_ bytes: Int) -> String { Int64(bytes).formatted(.byteCount(style: .file)) }

    // MARK: Settings

    func change(_ edit: (inout HistorySettings) -> Void) {
        var new = settings
        edit(&new)
        // If the app saved before the history loads, standard settings would replace the real settings.
        guard isLoaded, new != settings else { return }
        if settings.isPaused, !new.isPaused {
            // The user copied this during a pause. Thus the app does not record it.
            seenCount = board.changeCount
            unconfirmed = nil
            problem = nil
        }
        settings = new
        files.save(new) { [weak self] in self?.problem = "The settings could not be saved. \($0)" }
        removeExpired()
        updateTimer()
    }

    func exclude(_ app: SourceApp) {
        change { if !$0.excludes([app]) { $0.excluded.append(app) } }
    }

    func include(_ app: SourceApp) { change { $0.excluded.removeAll { $0.bundleID == app.bundleID } } }

    /// The app saved these items before the user excluded their app.
    var itemsFromExcludedApps: [ClipboardItem] {
        items.filter { item in !item.isPinned && item.source.map { settings.excludes([$0]) } ?? false }
    }

    func deleteItemsFromExcludedApps() { remove(Set(itemsFromExcludedApps.map(\.id))) }
}
