import AVKit
import Core
import SwiftUI

struct TrimView: View {
    @ViewState var file: URL?
    @ViewState private var facts: MediaFacts?
    @ViewState private var asset: AVURLAsset?
    @ViewState private var playback = TrimPlayer()
    @ViewState private var pictures: [CGImage?] = []
    @ViewState private var levels: [Float] = []
    @ViewState private var start = ""
    @ViewState private var end = ""
    @ViewState private var isExact = false
    @ViewState private var plan: TrimPlan?
    @ViewState private var problem: String?
    @ViewState private var job = FileJob()

    var body: some View {
        ToolPage("Trim audio or video") {
            if let file {
                if let facts {
                    if facts.hasVideo {
                        PlayerView(player: playback.player).frame(height: 190).clipShape(.rect(cornerRadius: 12)).accessibilityLabel("Preview")
                    }
                    HStack(spacing: 8) {
                        Button(playback.isPlaying ? "Pause" : "Play", systemImage: playback.isPlaying ? "pause.fill" : "play.fill", action: play)
                            .labelStyle(.iconOnly).buttonStyle(PlayButtonStyle())
                        TrimStrip(duration: facts.duration, pictures: pictures, levels: levels, start: time($start), end: time($end),
                                  position: playback.position) { playback.pause(); playback.seek($0) }
                            // Sound has no picture. This view only stops the sound when the panel closes.
                            .background { if !facts.hasVideo { PlayerView(player: playback.player).opacity(0.01).accessibilityHidden(true) } }
                    }
                    .disabled(job.isRunning)
                    HStack(spacing: 8) {
                        TimeField(label: "Start", text: $start)
                        Text(length).font(Style.caption).foregroundStyle(Style.textSecondary).monospacedDigit().frame(maxWidth: .infinity)
                        TimeField(label: "End", text: $end)
                    }
                    .padding(.leading, 6)
                    .disabled(job.isRunning)
                    SaveRow(job, originals: [file]).disabled(job.isRunning)
                } else if problem == nil {
                    StatusLine("Reading \(file.lastPathComponent)")
                }
                FileJobStatus(job, title: "Trimming")
            } else {
                FileDropArea("Drop a video or sound here", types: MediaFiles.allTypes, allowsMultiple: false) { file = $0.first }
            }
        } controls: {
            if facts?.hasVideo == true {
                SegmentedChoice("Cut", selection: $isExact, options: [(false, "Fast"), (true, "Exact")]).disabled(job.isRunning)
            }
        } footer: {
            footer
        }
        .task(id: file) { await load() }
        .task(id: Request(start: start, end: end, isExact: isExact, isReady: facts != nil)) { await makePlan() }
        .task(id: asset?.url) { await loadStrip() }
        .onDisappear { playback.pause() }
    }

    private struct Request: Equatable { let start: String, end: String, isExact: Bool, isReady: Bool }

    @ViewBuilder private var footer: some View {
        if file == nil {
            StatusLine("Drag the handles to choose the part to keep")
        } else {
            if let problem { StatusLine(problem, .failed) } else { StatusLine(plan?.note ?? "") }
            Button("Change file") { file = nil }.buttonStyle(.notchSecondary).disabled(job.isRunning)
            Button("Trim", action: trim).buttonStyle(.notchPrimary).disabled(plan == nil || problem != nil || job.isRunning)
        }
    }

    private var length: String {
        guard let from = MediaTime.parse(start), let to = MediaTime.parse(end), to > from else { return "" }
        return "\(MediaTime.exact(to - from)) selected"
    }

    /// The strip uses seconds and the fields use text. The two always show the same time.
    private func time(_ text: Binding<String>) -> Binding<Double> {
        let duration = facts?.duration ?? 0
        return Binding { min(MediaTime.parse(text.wrappedValue) ?? 0, duration) } set: { text.wrappedValue = MediaTime.exact($0) }
    }

    private func play() {
        guard let from = MediaTime.parse(start), let to = MediaTime.parse(end), to > from else { return }
        playback.toggle(from: from, to: min(to, facts?.duration ?? to))
    }

    private func loadStrip() async {
        (pictures, levels) = ([], [])
        guard let asset, let facts else { return }
        if facts.hasVideo {
            let shape = facts.size.height > 0 ? facts.size.width / facts.size.height : 1.6
            let count = min(max(Int((430 / (TrimContents.pictureHeight * shape)).rounded(.up)), 5), 16)
            pictures = Array(repeating: nil, count: count)
            await TrimContents.pictures(asset, duration: facts.duration, count: count) { index, picture in
                if !Task.isCancelled, pictures.indices.contains(index) { pictures[index] = picture }
            }
        } else {
            let found = try? await TrimContents.levels(asset, duration: facts.duration, count: 110)
            if !Task.isCancelled { levels = found ?? [] }
        }
    }

    private func load() async {
        playback.pause()
        playback.load(nil)
        (facts, asset, plan, problem) = (nil, nil, nil, nil)
        job.reset()
        guard let file else { return }
        do {
            let opened = try await MediaAsset.open(file)
            let loaded = try await MediaFacts.load(opened)
            guard !Task.isCancelled else { return }
            playback.load(opened)
            start = MediaTime.exact(0)
            end = MediaTime.exact(loaded.duration)
            facts = loaded
            asset = opened
        } catch {
            if !Task.isCancelled { problem = error.localizedDescription }
        }
    }

    private func makePlan() async {
        guard let facts, let asset else { return }
        // A drag changes the times continuously. The search for a keyframe waits for the end of it.
        try? await Task.sleep(for: .milliseconds(120))
        guard !Task.isCancelled else { return }
        guard let from = MediaTime.parse(start), let to = MediaTime.parse(end) else {
            plan = nil
            problem = "Write times as minutes and seconds, such as 1:02.5."
            return
        }
        do {
            let made = try await Trimmer.plan(asset, facts, start: from, end: to, exact: isExact)
            guard !Task.isCancelled else { return }
            plan = made
            problem = nil
        } catch {
            if !Task.isCancelled { (plan, problem) = (nil, error.localizedDescription) }
        }
    }

    private func trim() {
        guard let file, let from = MediaTime.parse(start), let to = MediaTime.parse(end) else { return }
        playback.pause()
        let isExact = isExact
        job.run { context in [try await Trimmer.trim(file, start: from, end: to, exact: isExact, context: context)] }
    }
}

/// A time that the user types.
private struct TimeField: View {
    let label: String
    @Binding var text: String

    var body: some View {
        HStack(spacing: 6) {
            Text(label).font(Style.caption).foregroundStyle(Style.textSecondary).accessibilityHidden(true)
            TextField(label, text: $text)
                .textFieldStyle(.plain)
                .font(Style.code)
                .foregroundStyle(Style.textPrimary)
                .padding(.horizontal, 8)
                .frame(width: 96, height: 24)
                .fieldBox()
        }
    }
}

private struct PlayButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 15, weight: .semibold))
            .foregroundStyle(Style.textPrimary)
            .frame(width: 40, height: TrimStrip.height)
            .background(Style.fillControl, in: .rect(cornerRadius: 8))
            .overlay { RoundedRectangle(cornerRadius: 8).fill(.white.opacity(configuration.isPressed ? 0.16 : 0)) }
            .contentShape(.rect)
    }
}

/// The picture of the player. The strip has the controls.
private struct PlayerView: NSViewRepresentable {
    let player: AVPlayer

    func makeNSView(context: Context) -> QuietPlayerView {
        let view = QuietPlayerView()
        view.controlsStyle = .none
        view.player = player
        return view
    }

    func updateNSView(_ view: QuietPlayerView, context: Context) { view.player = player }
    static func dismantleNSView(_ view: QuietPlayerView, coordinator: ()) { view.player?.pause() }
}

/// Stops the player when the panel closes. A tool stays in memory for some time after that. Thus no other code would
/// stop the sound.
/// The window of the closed panel is only as high as the notch. Thus no part of this view is visible.
final class QuietPlayerView: AVPlayerView {
    private var resizing: (any NSObjectProtocol)?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let resizing { NotificationCenter.default.removeObserver(resizing) }
        resizing = window.map { window in
            NotificationCenter.default.addObserver(forName: NSWindow.didResizeNotification, object: window, queue: .main) { [weak self] _ in
                // The views in the window get their new positions only after this.
                Task { @MainActor in self?.pauseIfHidden() }
            }
        }
        if window == nil { player?.pause() }
    }

    func pauseIfHidden() {
        if !visibleRect.intersects(bounds) { player?.pause() }
    }
}
