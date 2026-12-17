@preconcurrency import AVFoundation
import AppKit

enum RecordingKind: String, Sendable, CaseIterable {
    case voice, screen

    var fileName: String { self == .voice ? "Voice recording" : "Screen recording" }
    var fileExtension: String { self == .voice ? "m4a" : "mov" }
    var label: String { self == .voice ? "Recording your voice" : "Recording the screen" }

    /// Music for sound and Movies for video. QuickTime and other apps also use these folders.
    var folder: URL { self == .voice ? .musicDirectory : .moviesDirectory }
}

enum CaptureTrack: Sendable { case video, audio }

/// The data that a source will supply.
struct CaptureFormat: Sendable, Equatable {
    /// In pixels. Nil for only sound.
    var videoSize: CGSize?
    var hasAudio = true
}

enum CaptureEnd: Sendable {
    /// The user stopped the recording in a different place, such as the menu bar.
    case stoppedElsewhere
    /// Tells what occurred, such as "The microphone was disconnected."
    case failed(String)
}

/// The source of a recording. Real sources are `MicrophoneSource` and `ScreenSource`. Tests use simulated sound and
/// pictures.
protocol CaptureSource: AnyObject, Sendable {
    /// Asks for the permission if this is necessary. Throws a `CaptureProblem` if the user refused.
    func prepare() async throws -> CaptureFormat
    /// Each track calls `onSample` on one background queue, in sequence.
    func start(
        onSample: @escaping @Sendable (CMSampleBuffer, CaptureTrack) -> Void,
        onEnd: @escaping @Sendable (CaptureEnd) -> Void
    ) async throws
    func stop() async
    /// The current time, on the clock of the samples.
    var now: CMTime { get }
}

/// Pages of System Settings.
enum PrivacyPage: String, Sendable {
    case microphone = "Privacy_Microphone"
    case screen = "Privacy_ScreenCapture"

    var url: URL? { URL(string: "x-apple.systempreferences:com.apple.preference.security?\(rawValue)") }
    @MainActor func open() { if let url { NSWorkspace.shared.open(url) } }
}

struct CaptureProblem: Error, Equatable {
    var message: String
    var page: PrivacyPage?

    static let microphoneRefused = CaptureProblem(
        message: "Notchery may not use the microphone. Turn it on in System Settings, under Privacy & Security, Microphone.", page: .microphone)
    static let microphoneRestricted = CaptureProblem(message: "The microphone is blocked on this Mac, for example by Screen Time or your company.")
    static let noMicrophone = CaptureProblem(message: "No microphone found. Connect one and try again.")
    static let screenRefused = CaptureProblem(
        message: "Notchery may not record the screen yet. Turn it on in System Settings, under Screen & System Audio Recording. Then quit and open Notchery again.",
        page: .screen)
}
