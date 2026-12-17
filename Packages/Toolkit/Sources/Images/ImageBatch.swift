import AppKit
import Core
import Observation

/// The images in one tool. Each image has its own progress, cancel and errors.
@MainActor @Observable
final class ImageBatch {
    private(set) var items: [ImageItem] = []

    @ObservationIgnored private var hasLoaded = false

    /// Adds the files that opened the tool. It does this only one time, thus a removed image does not come back.
    func load(_ files: [URL]) {
        guard !hasLoaded else { return }
        hasLoaded = true
        add(files)
    }

    /// Ignores files that are already in the list.
    func add(_ files: [URL]) {
        var known = Set(items.map(\.file))
        let new = files.filter { known.insert($0).inserted }.map(ImageItem.init)
        guard !new.isEmpty else { return }
        items += new
        Task {
            // Each result draws the list again. Thus many images show their results in groups.
            var ready: [(item: ImageItem, result: Result<ImageInfo, any Error>)] = []
            var shown = ContinuousClock.now
            for item in new {
                ready.append((item, await item.read()))
                guard ContinuousClock.now - shown > .milliseconds(250) else { continue }
                ready.forEach { $0.item.show($0.result) }
                ready = []
                shown = .now
            }
            ready.forEach { $0.item.show($0.result) }
        }
    }

    func remove(_ item: ImageItem) {
        item.job.cancel()
        items.removeAll { $0 === item }
    }

    var isRunning: Bool { items.contains(where: \.job.isRunning) }

    /// Images that did not use `recipe` yet.
    func pending(_ recipe: ImageRecipe) -> [ImageItem] { items.filter { $0.needs(recipe) } }

    func start(_ recipe: ImageRecipe) { for item in pending(recipe) { item.start(recipe) } }

    func cancelAll() { for item in items where item.job.isRunning { item.job.cancel() } }

    func clear() { items.removeAll { !$0.job.isRunning } }

    /// Tells the user where the new files go.
    var savedWhere: String {
        let pasted = items.count(where: \.isPasted)
        if pasted == 0 { return "New files are saved next to the originals." }
        return pasted == items.count ? "New files are saved in Downloads."
            : "New files are saved next to the originals, or in Downloads for pasted images."
    }

    var hasAnimation: Bool { items.contains { $0.info?.isAnimated == true } }
}

@MainActor @Observable
final class ImageItem: Identifiable {
    let file: URL
    let job = FileJob()
    private(set) var info: ImageInfo?
    private(set) var problem: String?
    private(set) var outcome: ImageOutcome?
    private var lastRecipe: ImageRecipe?

    let isPasted: Bool

    init(_ file: URL) {
        self.file = file
        isPasted = PastedImage.contains(file)
    }

    func read() async -> Result<ImageInfo, any Error> {
        let file = file
        return await Task.detached(priority: .userInitiated) { Result { try ImageInfo.read(file) } }.value
    }

    func show(_ result: Result<ImageInfo, any Error>) {
        switch result {
        case .success(let info): self.info = info
        case .failure(let error): problem = error.localizedDescription
        }
    }

    func needs(_ recipe: ImageRecipe) -> Bool {
        guard !job.isRunning, problem == nil else { return false }
        return job.state == .cancelled || lastRecipe != recipe
    }

    func start(_ recipe: ImageRecipe) {
        lastRecipe = recipe
        outcome = nil
        let file = file
        job.run { [weak self] context in
            let outcome = try await ImageWork.run(file, recipe, context)
            await self?.finish(outcome)
            return outcome.file.map { [$0] } ?? []
        }
    }

    private func finish(_ outcome: ImageOutcome) { self.outcome = outcome }

    var line: ImageLine {
        ImageLine(name: file.lastPathComponent, info: info, problem: problem, job: job.state, outcome: outcome, verb: lastRecipe?.action.verb ?? "")
    }

    func act(_ action: ImageLine.Action, in batch: ImageBatch) {
        switch action {
        case .show: NSWorkspace.shared.activateFileViewerSelecting([outcome?.file ?? file])
        case .cancel: job.cancel()
        case .remove: batch.remove(self)
        }
    }
}

/// The text of a row.
struct ImageLine: Equatable {
    enum Action: String { case show = "Show", cancel = "Cancel", remove = "Remove" }
    var name: String
    var detail: String
    var state: FileRow.State
    var action: Action

    init(name: String, info: ImageInfo?, problem: String?, job: FileJob.State, outcome: ImageOutcome?, verb: String) {
        self.name = name
        (detail, state, action) = ("", .waiting, .remove)
        if let problem {
            (detail, state) = (problem, .failed)
            return
        }
        switch job {
        case .idle:
            guard let info else { detail = "Reading"; return }
            var facts = [info.fileSize.sizeText, info.kind == .svg ? "SVG" : info.size.text]
            if info.isAnimated { facts.append("animated") }
            if info.hasLocation { facts.append("has location") }
            detail = facts.joined(separator: ", ")
        case .running(let progress):
            action = .cancel
            // There is no report until the work on this image starts.
            guard progress > 0 else { detail = "Waiting"; return }
            detail = "\(verb), \(progress.formatted(.percent.precision(.fractionLength(0))))"
            state = .running(progress: progress)
        case .finished:
            switch outcome?.result {
            case .saved(let url, let size)?:
                self.name = url.lastPathComponent
                let sizes = "\(size.sizeText), was \(outcome?.originalSize.sizeText ?? "")"
                detail = ([sizes] + (outcome?.notes ?? [])).joined(separator: ". ")
                (state, action) = (.done, .show)
            case .kept(let reason)?: detail = reason
            case nil: break
            }
        case .failed(let message): (detail, state) = (message, .failed)
        case .cancelled: detail = "Cancelled"
        }
    }
}

extension ImageRecipe.Action {
    var verb: String {
        switch self {
        case .convert: "Converting"
        case .compress: "Compressing"
        case .resize: "Resizing"
        }
    }
}

extension Int {
    var sizeText: String { formatted(.byteCount(style: .file)) }
}
