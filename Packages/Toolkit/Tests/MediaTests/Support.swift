@preconcurrency import AVFoundation
import Foundation
@testable import Core
@testable import Media

/// A folder that goes away after the test.
func withFolder<T>(isolation: isolated (any Actor)? = #isolation, _ body: (URL) async throws -> T) async throws -> T {
    let folder = FileManager.default.temporaryDirectory.appending(path: "media-tests-\(UUID().uuidString)", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    return try await body(folder)
}

func names(in folder: URL) throws -> [String] { try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted() }

/// All the sound in a file as interleaved floats.
func sound(_ url: URL, channels: Int, rate: Double) async throws -> [Float] {
    let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
    let track = try await asset.loadTracks(withMediaType: .audio)[0]
    return try await onOwnThread { _ in
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: rate, AVNumberOfChannelsKey: channels, AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true, AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false])
        reader.add(output)
        guard reader.startReading() else { throw reader.error! }
        var all: [Float] = []
        while let sample = output.copyNextSampleBuffer() {
            guard let data = sample.dataBuffer else { continue }
            var piece = [Float](repeating: 0, count: data.dataLength / 4)
            try piece.withUnsafeMutableBytes { try data.copyDataBytes(to: $0) }
            all += piece
        }
        return all
    }
}

func loudness(_ samples: some Collection<Float>) -> Double {
    samples.isEmpty ? 0 : (samples.reduce(0.0) { $0 + Double($1 * $1) } / Double(samples.count)).squareRoot()
}

/// The time of each picture, and the number of its `Fixture` frame.
func pictures(_ url: URL) async throws -> [(time: Double, frame: Double)] {
    let asset = AVURLAsset(url: url)
    let track = try await asset.loadTracks(withMediaType: .video)[0]
    return try await onOwnThread { _ in
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
        reader.add(output)
        guard reader.startReading() else { throw reader.error! }
        var found: [(Double, Double)] = []
        while let sample = output.copyNextSampleBuffer() {
            guard let picture = sample.imageBuffer else { continue }
            CVPixelBufferLockBaseAddress(picture, .readOnly)
            let value = Double(CVPixelBufferGetBaseAddress(picture)!.load(as: UInt8.self)) / 255
            CVPixelBufferUnlockBaseAddress(picture, .readOnly)
            found.append((sample.presentationTimeStamp.seconds, (value - 0.15) / 0.7 * 60))
        }
        return found
    }
}

func duration(_ url: URL) async throws -> Double {
    try await AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true]).load(.duration).seconds
}

/// Simulated sound and pictures on a simulated clock. Thus no test uses a microphone or the screen.
final class FakeSource: CaptureSource, @unchecked Sendable {
    let format: CaptureFormat
    var refusal: CaptureProblem?
    var startError: CaptureProblem?
    /// Runs during the simulated permission question of macOS.
    var whileAsking: (@Sendable () async -> Void)?
    var now = CMTime(seconds: 1_000, preferredTimescale: 48_000)
    private(set) var stops = 0
    private(set) var onSample: (@Sendable (CMSampleBuffer, CaptureTrack) -> Void)?
    private(set) var onEnd: (@Sendable (CaptureEnd) -> Void)?

    init(_ format: CaptureFormat) { self.format = format }

    func prepare() async throws -> CaptureFormat {
        await whileAsking?()
        if let refusal { throw refusal }
        return format
    }

    func start(
        onSample: @escaping @Sendable (CMSampleBuffer, CaptureTrack) -> Void, onEnd: @escaping @Sendable (CaptureEnd) -> Void
    ) async throws {
        if let startError { throw startError }
        self.onSample = onSample
        self.onEnd = onEnd
    }

    func stop() async { stops += 1 }

    /// Sends sound in parts of a tenth of a second, and moves the clock forward.
    func play(seconds: Double, rate: Double = 48_000, channels: Int = 1, loud: Set<Int>? = nil) async throws {
        for _ in 0..<Int((seconds * 10).rounded()) {
            let time = now.seconds
            onSample?(Fixture.sound(from: time, frames: Int(rate / 10), rate: rate, channels: channels, loud: loud), .audio)
            now = now + CMTime(value: 4_800, timescale: 48_000)
            try await Task.sleep(for: .milliseconds(4))
        }
    }

    func show(_ frame: Int) {
        let picture = Fixture.pixelBuffer(format.videoSize!, brightness: Fixture.brightness(frame))
        onSample?(Fixture.videoSample(picture, at: now), .video)
    }
}
