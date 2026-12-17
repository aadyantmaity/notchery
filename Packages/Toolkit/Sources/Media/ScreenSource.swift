import AppKit
@preconcurrency import AVFoundation
@preconcurrency import ScreenCaptureKit

/// The item to record.
enum ScreenTarget: Equatable, Sendable {
    case display(CGDirectDisplayID)
    case window(CGWindowID)
    /// In points from the top left corner of the display.
    case area(CGDirectDisplayID, CGRect)
}

struct WindowChoice: Identifiable, Equatable, Sendable {
    let id: CGWindowID
    var app: String
    var title: String
    var size: CGSize
    var layer = 0
    var processID: pid_t

    /// Usual windows of other apps, in the sequence from the system, from front to back.
    static func useful(_ windows: [WindowChoice], ownProcess: pid_t) -> [WindowChoice] {
        windows.filter { $0.layer == 0 && $0.processID != ownProcess && !$0.app.isEmpty && $0.size.width >= 100 && $0.size.height >= 60 }
    }
}

/// Sizes and corners. This is only arithmetic, thus tests do not need a recording.
enum ScreenGeometry {
    /// Video must have even numbers of pixels.
    static func pixels(_ size: CGSize, scale: CGFloat) -> CGSize {
        func even(_ value: CGFloat) -> CGFloat { max((value * scale / 2).rounded(.down) * 2, 2) }
        return CGSize(width: even(size.width), height: even(size.height))
    }

    /// Changes the global coordinates of AppKit, which start at the bottom left, to points from the top left corner
    /// of the display.
    static func area(_ selection: CGRect, onScreen screen: CGRect) -> CGRect {
        let inside = selection.intersection(screen)
        guard !inside.isNull else { return .zero }
        return CGRect(x: inside.minX - screen.minX, y: screen.maxY - inside.maxY, width: inside.width, height: inside.height).integral
    }

    static let smallestArea: CGFloat = 32
}

/// The screen, a window or an area, with the microphone as an option. The app makes this only when the user pushes
/// the record button.
final class ScreenSource: NSObject, CaptureSource, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    private let target: ScreenTarget
    private let usesMicrophone: Bool
    private let videoQueue = DispatchQueue(label: "io.github.aadyantmaity.notchery.screen.video")
    private let audioQueue = DispatchQueue(label: "io.github.aadyantmaity.notchery.screen.audio")
    // `prepare` and `start` write these values before the first sample can arrive.
    private var filter: SCContentFilter?
    private var configuration: SCStreamConfiguration?
    /// `start` writes this on its own thread, and `now` and `stop` can read it at the same time.
    private var stream: SCStream? {
        get { lock.withLock { currentStream } }
        set { lock.withLock { currentStream = newValue } }
    }
    private let lock = NSLock()
    private var currentStream: SCStream?
    private var onSample: (@Sendable (CMSampleBuffer, CaptureTrack) -> Void)?
    private var onEnd: (@Sendable (CaptureEnd) -> Void)?

    init(_ target: ScreenTarget, microphone: Bool) {
        self.target = target
        usesMicrophone = microphone
    }

    var now: CMTime { (stream?.synchronizationClock ?? CMClock.hostTimeClock).time }

    /// macOS shows its own question the first time. The answer is applicable only after the user opens the app
    /// again.
    static func requestAccess() throws {
        guard CGPreflightScreenCaptureAccess() || CGRequestScreenCaptureAccess() else { throw CaptureProblem.screenRefused }
    }

    static func windows() async throws -> [WindowChoice] {
        try requestAccess()
        let content = try await content()
        return WindowChoice.useful(content.windows.map {
            WindowChoice(
                id: $0.windowID, app: $0.owningApplication?.applicationName ?? "", title: $0.title ?? "", size: $0.frame.size,
                layer: $0.windowLayer, processID: $0.owningApplication?.processID ?? 0)
        }, ownProcess: getpid())
    }

    private static func content() async throws -> SCShareableContent {
        do {
            return try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        } catch let error as SCStreamError where error.code == .userDeclined {
            throw CaptureProblem.screenRefused
        }
    }

    func prepare() async throws -> CaptureFormat {
        try Self.requestAccess()
        if usesMicrophone {
            try await MicrophoneSource.requestAccess()
            guard AVCaptureDevice.default(for: .audio) != nil else { throw CaptureProblem.noMicrophone }
        }
        let content = try await Self.content()
        let filter: SCContentFilter
        var area: CGRect?
        switch target {
        case .window(let id):
            guard let window = content.windows.first(where: { $0.windowID == id }) else {
                throw CaptureProblem(message: "That window is no longer open. Choose another one.")
            }
            filter = SCContentFilter(desktopIndependentWindow: window)
        case .display(let id), .area(let id, _):
            guard let display = content.displays.first(where: { $0.displayID == id }) else {
                throw CaptureProblem(message: "That display is no longer connected.")
            }
            // Does not record the notch panel and the other windows of this app.
            let own = content.applications.filter { $0.processID == getpid() }
            filter = SCContentFilter(display: display, excludingApplications: own, exceptingWindows: [])
            filter.includeMenuBar = true
            if case .area(_, let rect) = target { area = rect }
        }
        let size = ScreenGeometry.pixels(area?.size ?? filter.contentRect.size, scale: CGFloat(filter.pointPixelScale))
        let configuration = SCStreamConfiguration()
        configuration.width = Int(size.width)
        configuration.height = Int(size.height)
        if let area { configuration.sourceRect = area }
        configuration.minimumFrameInterval = CMTime(value: 1, timescale: 60)
        configuration.pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        configuration.colorMatrix = CGDisplayStream.yCbCrMatrix_ITU_R_709_2
        configuration.colorSpaceName = CGColorSpace.itur_709
        configuration.showsCursor = true
        configuration.queueDepth = 8
        configuration.captureMicrophone = usesMicrophone
        self.filter = filter
        self.configuration = configuration
        return CaptureFormat(videoSize: size, hasAudio: usesMicrophone)
    }

    func start(
        onSample: @escaping @Sendable (CMSampleBuffer, CaptureTrack) -> Void, onEnd: @escaping @Sendable (CaptureEnd) -> Void
    ) async throws {
        guard let filter, let configuration else { return }
        self.onSample = onSample
        self.onEnd = onEnd
        let stream = SCStream(filter: filter, configuration: configuration, delegate: self)
        try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: videoQueue)
        if usesMicrophone { try stream.addStreamOutput(self, type: .microphone, sampleHandlerQueue: audioQueue) }
        self.stream = stream
        try await stream.startCapture()
    }

    func stop() async {
        // This fails if the stream already ended by itself. That is not a problem.
        try? await stream?.stopCapture()
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        switch type {
        case .screen: if Self.hasNewPicture(sampleBuffer) { onSample?(sampleBuffer, .video) }
        case .microphone: onSample?(sampleBuffer, .audio)
        default: break
        }
    }

    /// The stream also sends a report when nothing changed. These reports have no picture.
    static func hasNewPicture(_ sample: CMSampleBuffer) -> Bool {
        let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]]
        guard let status = attachments?.first?[.status] as? Int else { return false }
        return SCFrameStatus(rawValue: status) == .complete
    }

    func stream(_ stream: SCStream, didStopWithError error: any Error) {
        onEnd?(Self.end(for: error))
    }

    static func end(for error: any Error) -> CaptureEnd {
        guard let error = error as? SCStreamError else { return .failed("The screen recording was interrupted.") }
        return switch error.code {
        case .userStopped: .stoppedElsewhere
        case .noWindowList, .noCaptureSource: .failed("What was being recorded is no longer there.")
        default: .failed("macOS stopped the screen recording.")
        }
    }
}
