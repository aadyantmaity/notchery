import AVFoundation
import Core
import SwiftUI

public enum MediaModule: ToolModule {
    /// This is here and not in a view. Thus a recording continues when the panel closes.
    @MainActor static let recorder = Recorder()
    @MainActor private static let stopButton = StopButton { Task { await recorder.stop() } }

    @MainActor public static func start(_ context: ToolkitContext) {
        recorder.notch = context.notch
        recorder.onPhaseChange = { stopButton.update($0) }
    }

    /// Completes the file of the current recording before the app quits.
    @MainActor public static func stop() { recorder.stopNow() }

    @MainActor public static var permissions: [Permission] {
        [
            Permission(
                id: "microphone", name: "Microphone", purpose: "For the voice recorder, and for sound in screen recordings.",
                page: PrivacyPage.microphone.rawValue,
                state: {
                    switch AVCaptureDevice.authorizationStatus(for: .audio) {
                    case .authorized: .on
                    case .notDetermined: .notAsked
                    default: .off
                    }
                },
                request: { _ = try? await MicrophoneSource.requestAccess() }),
            Permission(
                id: "screen", name: "Screen recording", purpose: "For the screen recorder.", page: PrivacyPage.screen.rawValue, needsReopening: true,
                state: { CGPreflightScreenCaptureAccess() ? .on : .notAsked },
                request: { _ = CGRequestScreenCaptureAccess() }),
        ]
    }

    public static var tools: [Tool] {
        [
            Tool(
                id: "video-converter", name: "Video converter", summary: "MP4 or MOV, H.264 or HEVC", inputLabel: "Video",
                symbol: "film", category: .media,
                keywords: ["mp4", "mov", "h264", "h.264", "hevc", "h265", "convert", "quicktime", "movie", "compress"],
                match: { MediaFiles.converterScore($0) },
                makeView: { AnyView(VideoConverterView(files: $0.files)) }
            ),
            Tool(
                id: "mp4-to-mp3", name: "Convert to MP3", summary: "The sound of any video or recording", inputLabel: "Media",
                symbol: "music.note", category: .media,
                keywords: ["mp4", "audio", "sound", "extract", "m4a", "wav", "video", "lame", "song"],
                match: { MediaFiles.mp3Score($0) },
                makeView: { AnyView(MP3View(files: $0.files)) }
            ),
            Tool(
                id: "trim-media", name: "Trim audio or video", summary: "Keep only a part", inputLabel: "Media",
                symbol: "scissors", category: .media,
                keywords: ["cut", "clip", "shorten", "crop", "split", "length", "mp3", "mp4"], panel: .large,
                match: { MediaFiles.trimScore($0) },
                makeView: { AnyView(TrimView(file: $0.files.first)) }
            ),
            Tool(
                id: "voice-recorder", name: "Voice recorder", summary: "Record the microphone",
                symbol: "mic", category: .media,
                keywords: ["audio", "sound", "memo", "dictate", "microphone", "note"],
                makeView: { _ in AnyView(VoiceRecorderView(recorder: recorder)) }
            ),
            Tool(
                id: "screen-recorder", name: "Screen recorder", summary: "Screen, window or area",
                symbol: "record.circle", category: .media,
                keywords: ["capture", "video", "screencast", "display", "demo", "record"],
                makeView: { _ in AnyView(ScreenRecorderView(recorder: recorder)) }
            ),
        ]
    }
}
