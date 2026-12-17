import AppKit
import Core
import SwiftUI

/// The view of the two recorders during and after a recording.
private struct RecorderPage<Setup: View, Actions: View>: View {
    let title: String
    let kind: RecordingKind
    let recorder: Recorder
    let hint: String
    @ViewBuilder let setup: Setup
    @ViewBuilder let actions: Actions
    @ViewState private var recorderFolder = RecorderFolder.shared

    var body: some View {
        ToolPage(title) {
            if recorder.isBusy {
                RecordingRow(recorder: recorder)
            } else {
                setup
                SaveRow(Binding { recorderFolder.once } set: { recorderFolder.once = $0 }, usual: "in \(kind == .voice ? "Music" : "Movies")")
                outcome
            }
        } footer: {
            if recorder.isBusy {
                StatusLine(status)
                stopButton
            } else {
                StatusLine(hint)
                actions
            }
        }
    }

    private var status: String {
        switch recorder.phase {
        case .idle: ""
        case .starting: "If macOS asks for permission, allow it to record"
        case .recording(let running, _): running == kind ? "You can close the panel. It keeps recording." : "Stop this before you start another one"
        case .saving: "Saving"
        }
    }

    @ViewBuilder private var stopButton: some View {
        switch recorder.phase {
        case .starting: Button("Cancel") { Task { await recorder.stop() } }.buttonStyle(.notchSecondary)
        case .recording:
            Button("Stop", systemImage: "stop.fill") { Task { await recorder.stop() } }.buttonStyle(.notchPrimary).keyboardShortcut(.defaultAction)
        case .idle, .saving: EmptyView()
        }
    }

    @ViewBuilder private var outcome: some View {
        switch recorder.outcomes[kind] {
        case nil: EmptyView()
        case .saved(let url, let note):
            FileRow(name: url.lastPathComponent, detail: note ?? "Saved in \(url.deletingLastPathComponent().lastPathComponent)", state: .done, actionTitle: "Show") {
                NSWorkspace.shared.activateFileViewerSelecting([url])
            }
        case .failed(let message, let page):
            VStack(alignment: .leading, spacing: 6) {
                ErrorRow(message)
                if let page { Button("Open System Settings") { page.open() }.buttonStyle(.notchSecondary).padding(.leading, 6) }
            }
        }
    }
}

/// A red dot, the time and the sound level.
private struct RecordingRow: View {
    let recorder: Recorder

    var body: some View {
        HStack(spacing: 10) {
            if case .recording(let kind, _) = recorder.phase {
                Image(systemName: "record.circle.fill").foregroundStyle(Style.textFailed).accessibilityHidden(true)
                TimelineView(.periodic(from: .now, by: 0.1)) { timeline in
                    HStack(spacing: 10) {
                        Text(MediaTime.clock(recorder.elapsed(at: timeline.date))).font(Style.headline).monospacedDigit()
                            .accessibilityLabel(kind.label)
                            .accessibilityValue(MediaTime.clock(recorder.elapsed(at: timeline.date)))
                        // People hear loudness on a logarithmic scale. Thus a linear bar would almost not move for a
                        // voice.
                        ProgressBar(value: recorder.level > 0 ? Double(1 + log10(recorder.level) / 2.5) : 0)
                            .accessibilityHidden(true)
                            .opacity(recorder.hasAudio ? 1 : 0)
                    }
                }
            } else {
                Spinner()
                Text(recorder.phase.kind?.fileName ?? "").font(Style.headline)
                Spacer(minLength: 0)
            }
        }
        .foregroundStyle(Style.textPrimary)
        .padding(.horizontal, 6)
        .frame(height: Style.rowHeight)
    }
}

struct VoiceRecorderView: View {
    @Environment(ToolkitContext.self) private var context
    let recorder: Recorder

    var body: some View {
        RecorderPage(title: "Voice recorder", kind: .voice, recorder: recorder, hint: "Makes an M4A file") {
            EmptyView()
        } actions: {
            Button("Record", systemImage: "record.circle") {
                let notch = context.notch
                Task { await record(.voice, MicrophoneSource(), with: recorder, notch) }
            }
            .buttonStyle(.notchPrimary)
        }
    }
}

/// The folder for only the next recording.
@MainActor @Observable
private final class RecorderFolder {
    static let shared = RecorderFolder()
    var once: SavedFolder?
}

/// Keeps the panel open while macOS asks for the permission. Thus the app gets the answer.
@MainActor
private func record(_ kind: RecordingKind, _ source: any CaptureSource, with recorder: Recorder, _ notch: NotchStore) async {
    notch.hold("recording")
    let chosen = RecorderFolder.shared.once ?? SaveLocation.shared.folder
    RecorderFolder.shared.once = nil
    await recorder.start(kind, from: source, chosen: chosen)
    notch.release("recording")
}

struct ScreenRecorderView: View {
    enum Mode: CaseIterable { case display, window, area }

    @Environment(ToolkitContext.self) private var context
    let recorder: Recorder
    @ViewState private var mode = Mode.display
    @ViewState private var display: CGDirectDisplayID?
    /// Always off until the user sets it to on.
    @ViewState private var usesMicrophone = false
    @ViewState private var windows: [WindowChoice]?
    @ViewState private var picker = AreaPicker()

    var body: some View {
        RecorderPage(title: "Screen recorder", kind: .screen, recorder: recorder, hint: "Makes a MOV file") {
            HStack(spacing: 8) {
                SegmentedChoice("What to record", selection: $mode, options: [(.display, "Screen"), (.window, "Window"), (.area, "Area")])
                Spacer(minLength: 0)
                Checkbox("Microphone", isOn: $usesMicrophone)
            }
            if mode == .display, NSScreen.screens.count > 1 {
                Picker("Display", selection: Binding { display ?? Self.displayUnderPointer } set: { display = $0 }) {
                    ForEach(Self.displays, id: \.id) { Text($0.name).tag(Optional($0.id)) }
                }
                .font(Style.caption)
                .padding(.horizontal, 6)
            }
            if mode == .window, let windows {
                if windows.isEmpty {
                    EmptyState("No windows to record", detail: "Open the window first, then look again.")
                } else {
                    VStack(spacing: 2) { ForEach(windows) { window in WindowRow(window: window) { start(.window(window.id)) } } }
                }
            }
        } actions: {
            Button(actionTitle, systemImage: "record.circle", action: press).buttonStyle(.notchPrimary)
        }
        .onChange(of: mode) { windows = nil }
        .onChange(of: recorder.phase) { if recorder.isBusy { windows = nil } }
    }

    private var actionTitle: String {
        switch mode {
        case .display: "Record"
        case .window: windows == nil ? "Choose window" : "Look again"
        case .area: "Choose area"
        }
    }

    private func press() {
        switch mode {
        case .display: if let id = display ?? Self.displayUnderPointer { start(.display(id)) }
        case .window: Task { await listWindows() }
        case .area: Task { await pickArea() }
        }
    }

    private func start(_ target: ScreenTarget) {
        let (source, notch) = (ScreenSource(target, microphone: usesMicrophone), context.notch)
        Task { await record(.screen, source, with: recorder, notch) }
    }

    private func listWindows() async {
        recorder.dismiss(.screen)
        do {
            windows = try await ScreenSource.windows()
        } catch {
            recorder.fail(.screen, error as? CaptureProblem ?? CaptureProblem(message: error.localizedDescription))
        }
    }

    /// Asks for the permission first. Thus the user does not select an area without a result.
    private func pickArea() async {
        recorder.dismiss(.screen)
        do {
            try ScreenSource.requestAccess()
        } catch {
            recorder.fail(.screen, error as? CaptureProblem ?? .screenRefused)
            return
        }
        if let picked = await picker.pick() { start(.area(picked.display, picked.area)) }
    }

    private static func id(_ screen: NSScreen) -> CGDirectDisplayID? {
        (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
    }
    private static var displays: [(id: CGDirectDisplayID, name: String)] {
        NSScreen.screens.compactMap { screen in id(screen).map { ($0, screen.localizedName) } }
    }
    private static var displayUnderPointer: CGDirectDisplayID? {
        (NSScreen.screens.first { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) } ?? NSScreen.main).flatMap(id)
    }
}

private struct WindowRow: View {
    let window: WindowChoice
    let record: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Text(window.app).font(Style.headline).foregroundStyle(Style.textPrimary).lineLimit(1).layoutPriority(1)
            Text(window.title).font(Style.caption).foregroundStyle(Style.textSecondary).lineLimit(1).truncationMode(.middle)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button("Record", action: record).buttonStyle(.notchSecondary)
                .accessibilityLabel("Record \(window.app), \(window.title)")
        }
        .padding(.leading, 6)
        .frame(height: Style.rowHeight)
    }
}
