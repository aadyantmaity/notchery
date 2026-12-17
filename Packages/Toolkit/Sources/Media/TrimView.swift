import AVKit
import Core
import SwiftUI

struct TrimView: View {
    @ViewState var file: URL?
    @ViewState private var facts: MediaFacts?
    @ViewState private var asset: AVURLAsset?
    @ViewState private var player = AVPlayer()
    @ViewState private var start = ""
    @ViewState private var end = ""
    @ViewState private var isExact = false
    @ViewState private var plan: TrimPlan?
    @ViewState private var problem: String?
    @ViewState private var job = FileJob()

    var body: some View {
        ToolPage("Trim audio or video") {
            if let file {
                if facts != nil {
                    PlayerView(player: player)
                        .frame(height: facts?.hasVideo == true ? 130 : 44)
                        .clipShape(.rect(cornerRadius: 12))
                        .accessibilityLabel("Preview")
                    HStack(spacing: 6) {
                        TimeField(label: "Start", text: $start) { start = MediaTime.exact(player.currentTime().seconds) }
                        TimeField(label: "End", text: $end) { end = MediaTime.exact(player.currentTime().seconds) }
                    }
                    .disabled(job.isRunning)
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
        .onDisappear { player.pause() }
    }

    private struct Request: Equatable { let start: String, end: String, isExact: Bool, isReady: Bool }

    @ViewBuilder private var footer: some View {
        if file == nil {
            StatusLine("Play it, then mark the start and the end")
        } else {
            if let problem { StatusLine(problem, .failed) } else { StatusLine(plan?.note ?? length) }
            Button("Change") { file = nil }.buttonStyle(.notchSecondary).disabled(job.isRunning)
            Button("Trim", action: trim).buttonStyle(.notchPrimary).disabled(plan == nil || problem != nil || job.isRunning)
        }
    }

    private var length: String { plan.map { "\(MediaTime.exact($0.end - $0.start)) long" } ?? "" }

    private func load() async {
        player.replaceCurrentItem(with: nil)
        (facts, asset, plan, problem) = (nil, nil, nil, nil)
        job.reset()
        guard let file else { return }
        do {
            let opened = try await MediaAsset.open(file)
            let loaded = try await MediaFacts.load(opened)
            guard !Task.isCancelled else { return }
            player.replaceCurrentItem(with: AVPlayerItem(asset: opened))
            start = MediaTime.exact(0)
            end = MediaTime.exact(loaded.duration)
            asset = opened
            facts = loaded
        } catch {
            if !Task.isCancelled { problem = error.localizedDescription }
        }
    }

    private func makePlan() async {
        guard let facts, let asset else { return }
        plan = nil
        guard let from = MediaTime.parse(start), let to = MediaTime.parse(end) else {
            problem = "Write times as minutes and seconds, such as 1:02.5."
            return
        }
        do {
            let made = try await Trimmer.plan(asset, facts, start: from, end: to, exact: isExact)
            guard !Task.isCancelled else { return }
            plan = made
            problem = nil
        } catch {
            if !Task.isCancelled { problem = error.localizedDescription }
        }
    }

    private func trim() {
        guard let file, let from = MediaTime.parse(start), let to = MediaTime.parse(end) else { return }
        player.pause()
        let isExact = isExact
        job.run { context in [try await Trimmer.trim(file, start: from, end: to, exact: isExact, context: context)] }
    }
}

/// A time that the user types, with a button that gets it from the preview.
private struct TimeField: View {
    let label: String
    @Binding var text: String
    let useCurrent: () -> Void

    var body: some View {
        // The name is above the field. Thus the field has space for a time of more than one hour.
        VStack(alignment: .leading, spacing: 4) {
            Text(label).font(Style.caption).foregroundStyle(Style.textSecondary).padding(.leading, 6).accessibilityHidden(true)
            HStack(spacing: 4) {
                TextField(label, text: $text)
                    .textFieldStyle(.plain)
                    .font(Style.code)
                    .foregroundStyle(Style.textPrimary)
                    .padding(.horizontal, 8)
                    .frame(height: 24)
                    .fieldBox()
                Button("Set", action: useCurrent).buttonStyle(.notchSecondary)
                    .help("Use the time the preview is at")
                    .accessibilityLabel("Set \(label.lowercased()) to where the preview is")
            }
        }
    }
}

/// The system player with its usual controls.
private struct PlayerView: NSViewRepresentable {
    let player: AVPlayer

    func makeNSView(context: Context) -> QuietPlayerView {
        let view = QuietPlayerView()
        view.controlsStyle = .inline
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
