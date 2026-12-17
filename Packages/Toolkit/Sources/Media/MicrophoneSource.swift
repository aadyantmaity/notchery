@preconcurrency import AVFoundation
import Synchronization

/// The microphone from System Settings. The app makes this only when the user pushes the record button.
final class MicrophoneSource: NSObject, CaptureSource, AVCaptureAudioDataOutputSampleBufferDelegate, @unchecked Sendable {
    private let session = AVCaptureSession()
    /// All work with `session` runs on this queue. The start can take one second.
    private let control = DispatchQueue(label: "io.github.aadyantmaity.notchery.microphone.control")
    private let samples = DispatchQueue(label: "io.github.aadyantmaity.notchery.microphone.samples")
    private let observers = Mutex<[Token]>([])
    private let deviceID = Mutex<String?>(nil)
    private var onSample: (@Sendable (CMSampleBuffer, CaptureTrack) -> Void)?

    var now: CMTime { CMClock.hostTimeClock.time }

    /// Asks the user the first time. After that, macOS keeps the answer.
    static func requestAccess() async throws {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: return
        case .notDetermined: guard await AVCaptureDevice.requestAccess(for: .audio) else { throw CaptureProblem.microphoneRefused }
        case .restricted: throw CaptureProblem.microphoneRestricted
        default: throw CaptureProblem.microphoneRefused
        }
    }

    func prepare() async throws -> CaptureFormat {
        try await Self.requestAccess()
        guard let device = AVCaptureDevice.default(for: .audio) else { throw CaptureProblem.noMicrophone }
        deviceID.withLock { $0 = device.uniqueID }
        return CaptureFormat(videoSize: nil, hasAudio: true)
    }

    func start(
        onSample: @escaping @Sendable (CMSampleBuffer, CaptureTrack) -> Void, onEnd: @escaping @Sendable (CaptureEnd) -> Void
    ) async throws {
        let id = deviceID.withLock { $0 }
        try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, any Error>) in
            control.async { [self] in done.resume(with: Result { try begin(id, onSample: onSample, onEnd: onEnd) }) }
        }
    }

    private func begin(
        _ id: String?, onSample: @escaping @Sendable (CMSampleBuffer, CaptureTrack) -> Void, onEnd: @escaping @Sendable (CaptureEnd) -> Void
    ) throws {
        guard let device = id.flatMap(AVCaptureDevice.init(uniqueID:)) else { throw CaptureProblem.noMicrophone }
        let input = try AVCaptureDeviceInput(device: device)
        let output = AVCaptureAudioDataOutput()
        guard session.canAddInput(input), session.canAddOutput(output) else {
            throw CaptureProblem(message: "\(device.localizedName) cannot be used for recording.")
        }
        self.onSample = onSample
        session.addInput(input)
        session.addOutput(output)
        output.setSampleBufferDelegate(self, queue: samples)
        let name = device.localizedName
        let center = NotificationCenter.default
        let gone = center.addObserver(forName: AVCaptureDevice.wasDisconnectedNotification, object: nil, queue: nil) { note in
            if (note.object as? AVCaptureDevice)?.uniqueID == id { onEnd(.failed("\(name) was disconnected.")) }
        }
        let broke = center.addObserver(forName: AVCaptureSession.runtimeErrorNotification, object: session, queue: nil) { _ in
            onEnd(.failed("\(name) stopped working."))
        }
        let tokens = [Token(gone), Token(broke)]
        observers.withLock { $0 = tokens }
        session.startRunning()
        guard session.isRunning else {
            removeObservers()
            throw CaptureProblem(message: "\(name) could not be started.")
        }
    }

    func stop() async {
        removeObservers()
        await withCheckedContinuation { done in
            control.async { [self] in
                session.stopRunning()
                done.resume()
            }
        }
    }

    private func removeObservers() {
        observers.withLock { tokens in
            for token in tokens { NotificationCenter.default.removeObserver(token.value) }
            tokens = []
        }
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        onSample?(sampleBuffer, .audio)
    }

    /// The code only returns this to the notification center.
    private final class Token: @unchecked Sendable {
        let value: any NSObjectProtocol
        init(_ value: any NSObjectProtocol) { self.value = value }
    }
}
