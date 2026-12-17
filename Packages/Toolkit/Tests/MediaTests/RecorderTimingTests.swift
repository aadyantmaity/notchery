@preconcurrency import AVFoundation
import Core
import Testing
@testable import Media

private let plenty: @Sendable (URL) -> Int64? = { _ in 1_000_000_000_000 }

/// The time of each loud part of a tenth of a second, on the clock of the player.
private func loudTimes(_ url: URL) async throws -> [Double] {
    let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
    let track = try await asset.loadTracks(withMediaType: .audio)[0]
    return try await onOwnThread { _ in
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 48_000, AVNumberOfChannelsKey: 1, AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true, AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false])
        reader.add(output)
        reader.startReading()
        var loud = Set<Int>()
        while let sample = output.copyNextSampleBuffer() {
            guard let data = sample.dataBuffer else { continue }
            var piece = [Float](repeating: 0, count: data.dataLength / 4)
            try piece.withUnsafeMutableBytes { try data.copyDataBytes(to: $0) }
            let start = sample.presentationTimeStamp.seconds
            for (index, value) in piece.enumerated() where abs(value) > 0.3 { loud.insert(Int((start + Double(index) / 48_000) * 10)) }
        }
        return loud.sorted().map { Double($0) / 10 }
    }
}
private func parts(_ times: [Double]) -> String {
    var found: [(Double, Double)] = []
    for time in times { if let last = found.last, time - last.1 < 0.25 { found[found.count - 1].1 = time } else { found.append((time, time)) } }
    return found.map { String(format: "%.1f-%.1f", $0.0, $0.1 + 0.1) }.joined(separator: ", ")
}

@Suite(.serialized) @MainActor struct RecorderTimingTests {
    /// The microphone stops for 3 s, for example when headphones connect.
    @Test(arguments: [RecordingKind.voice, .screen], [48_000.0, 44_100]) func aGapInTheSoundKeepsTheTimes(kind: RecordingKind, rate: Double) async throws {
        try await withFolder { (folder: URL) async throws in
            let recorder = Recorder(freeSpace: plenty)
            let source = FakeSource(CaptureFormat(videoSize: kind == .screen ? CGSize(width: 320, height: 240) : nil, hasAudio: true))
            await recorder.start(kind, from: source, in: folder)
            for second in 0..<8 {
                for tenth in 0..<10 {
                    if kind == .screen { source.show(second * 10 + tenth) }
                    if !(2..<5).contains(second) { source.onSample?(Fixture.sound(from: source.now.seconds, frames: Int(rate / 10), rate: rate, channels: 1), .audio) }
                    source.now = source.now + CMTime(value: 4_800, timescale: 48_000)
                    try await Task.sleep(for: .milliseconds(5))
                }
                recorder.tick()
            }
            await recorder.stop()
            guard case .saved(let url, _) = recorder.outcomes[kind] else { Issue.record("not saved"); return }
            let loud = try await loudTimes(url)
            say("gap \(kind) \(rate): sound at \(parts(loud)), expected 0.0-2.0, 5.0-8.0, duration \(try await duration(url))")
            #expect(!loud.contains { $0 > 2.2 && $0 < 4.7 })
            #expect(loud.contains { $0 > 7.5 })
        }
    }
    @Test func soundStartsLaterThanThePicture() async throws {
        try await withFolder { (folder: URL) async throws in
            let recorder = Recorder(freeSpace: plenty), source = FakeSource(CaptureFormat(videoSize: CGSize(width: 320, height: 240), hasAudio: true))
            await recorder.start(.screen, from: source, in: folder)
            for tenth in 0..<50 {
                source.show(tenth)
                if tenth >= 15 { source.onSample?(Fixture.sound(from: source.now.seconds, frames: 4_800, rate: 48_000, channels: 1), .audio) }
                source.now = source.now + CMTime(value: 4_800, timescale: 48_000)
                try await Task.sleep(for: .milliseconds(5))
            }
            await recorder.stop()
            guard case .saved(let url, _) = recorder.outcomes[.screen] else { Issue.record("not saved"); return }
            let loud = try await loudTimes(url)
            say("sound starts at 1.5: \(parts(loud))")
            #expect(abs((loud.first ?? 0) - 1.5) < 0.15)
        }
    }

    @Test func shortFLACCanBeOpened() async throws {
        try await withFolder { (folder: URL) async throws in
            let wav = folder.appending(path: "S.wav"), flac = folder.appending(path: "S.flac")
            try writePCM(wav, bits: 16, rate: 44_100, channels: 1, seconds: 4)
            try autoreleasepool {
                let input = try AVAudioFile(forReading: wav)
                let output = try AVAudioFile(forWriting: flac, settings: [AVFormatIDKey: kAudioFormatFLAC, AVSampleRateKey: 44_100, AVNumberOfChannelsKey: 1])
                let buffer = AVAudioPCMBuffer(pcmFormat: input.processingFormat, frameCapacity: AVAudioFrameCount(input.length))!
                try input.read(into: buffer)
                try output.write(from: buffer)
            }
            for length in [0.01, 0.05, 0.1, 0.11, 0.2, 0.5, 1] {
                if length <= 0.1 {
                    await #expect(throws: Problem.self) { try await Trimmer.trim(flac, start: 1, end: 1 + length, exact: false, context: FileJobContext()) }
                    continue
                }
                let made = try await Trimmer.trim(flac, start: 1, end: 1 + length, exact: false, context: FileJobContext())
                let frames = (try? AVAudioFile(forReading: made).length) ?? -1
                let player = (try? await duration(made)) ?? -1
                say("flac \(length) s: \(try Data(contentsOf: made).count) bytes, AVAudioFile \(frames) frames, AVURLAsset \(player)")
                #expect(player > 0)
            }
        }
    }

    /// A small disk that really becomes full. The path comes from SMALL_DISK.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["SMALL_DISK"] != nil)) func theDiskReallyBecomesFull() async throws {
        let disk = URL(filePath: ProcessInfo.processInfo.environment["SMALL_DISK"]!)
        func clean() { for name in (try? names(in: disk)) ?? [] where !name.hasPrefix(".") { try? FileManager.default.removeItem(at: disk.appending(path: name)) } }
        clean()
        defer { clean() }
        for free in [8_000_000, 3_000_000, 100_000] {
            clean()
            fill(disk, leaving: free)
            let left = try FileManager.default.attributesOfFileSystem(forPath: disk.path)[.systemFreeSize] as! Int
            let recorder = Recorder(freeSpace: plenty), source = FakeSource(CaptureFormat(videoSize: CGSize(width: 640, height: 480), hasAudio: true))
            await recorder.start(.screen, from: source, in: disk)
            var sent = 0
            for frame in 0..<3_000 where recorder.phase != .idle {
                let picture = Fixture.pixelBuffer(CGSize(width: 640, height: 480), brightness: 0.5)
                CVPixelBufferLockBaseAddress(picture, [])
                let base = CVPixelBufferGetBaseAddress(picture)!.assumingMemoryBound(to: UInt32.self)
                for index in 0..<(CVPixelBufferGetDataSize(picture) / 4) { base[index] = UInt32.random(in: 0...UInt32.max) }
                CVPixelBufferUnlockBaseAddress(picture, [])
                source.onSample?(Fixture.videoSample(picture, at: source.now), .video)
                if frame % 3 == 0 { source.onSample?(Fixture.sound(from: source.now.seconds, frames: 4_800, rate: 48_000, channels: 1), .audio) }
                source.now = source.now + CMTime(value: 1_600, timescale: 48_000)
                sent = frame
                try await Task.sleep(for: .milliseconds(2))
                if frame % 30 == 0 { recorder.tick() }
            }
            if recorder.phase != .idle { await recorder.stop() }
            var found = "no file"
            if case .saved(let url, _) = recorder.outcomes[.screen] { found = "\((try? await duration(url)) ?? -1) s playable" }
            say("full disk, \(left) free: ended after \(Double(sent) / 30) s, \(String(describing: recorder.outcomes[.screen])), \(found), files \(try names(in: disk))")
        }
        clean()
        // A conversion without sufficient space.
        let source = disk.appending(path: "Film.mov")
        try await Fixture(size: .init(width: 1280, height: 720), seconds: 10).write(to: source)
        fill(disk, leaving: 60_000)
        for kind in 0..<3 {
            do {
                let url = kind == 0 ? try await VideoConverter.convert(source, .init(codec: .hevc), context: FileJobContext())
                    : kind == 1 ? try await MP3Converter.convert(source, kilobits: 320, context: FileJobContext())
                    : try await Trimmer.trim(source, start: 1.2, end: 9, exact: true, context: FileJobContext())
                say("full disk job \(kind): OK \(url.lastPathComponent) \((try? await duration(url)) ?? -1)")
            } catch { say("full disk job \(kind): \(error.localizedDescription)") }
            say("files \(try names(in: disk))")
        }
    }

    /// The microphone does not answer, for example because a Bluetooth device hangs.
    @Test func aDeviceThatHangsDoesNotBlockTheRecorder() async throws {
        final class Hanging: CaptureSource, @unchecked Sendable {
            let inner = FakeSource(CaptureFormat(videoSize: nil, hasAudio: true))
            var waiting: CheckedContinuation<Void, Never>?
            var now: CMTime { inner.now }
            func prepare() async throws -> CaptureFormat { try await inner.prepare() }
            func start(onSample: @escaping @Sendable (CMSampleBuffer, CaptureTrack) -> Void, onEnd: @escaping @Sendable (CaptureEnd) -> Void) async throws {
                try await inner.start(onSample: onSample, onEnd: onEnd)
            }
            func stop() async { await withCheckedContinuation { waiting = $0 } }
        }
        try await withFolder { (folder: URL) async throws in
            let recorder = Recorder(freeSpace: plenty), source = Hanging()
            await recorder.start(.voice, from: source, in: folder)
            try await source.inner.play(seconds: 1)
            Task { await recorder.stop() }
            try await Task.sleep(for: .seconds(5))
            #expect(recorder.phase == .idle && recorder.outcomes[.voice] != nil, "the file is complete, but the tool shows Saving")
            let second = FakeSource(CaptureFormat(videoSize: nil, hasAudio: true))
            await recorder.start(.voice, from: second, in: folder)
            say("hanging stop: after 5 s \(recorder.phase), outcome \(String(describing: recorder.outcomes[.voice])), a new recording started \(second.onSample != nil), file \((try? await duration(folder.appending(path: names(in: folder)[0]))) ?? -1) s")
            #expect(second.onSample != nil, "a new recording must start")
            await recorder.stop()
            source.waiting?.resume()
        }
    }

    /// Start, stop and memory, many times.
    @Test func manyRecordingsUseNoMoreMemory() async throws {
        try await withFolder { (folder: URL) async throws in
            let recorder = Recorder(freeSpace: plenty)
            weak var last: FakeSource?
            var sizes: [Double] = []
            for round in 0..<300 {
                let source = FakeSource(CaptureFormat(videoSize: CGSize(width: 320, height: 240), hasAudio: true))
                last = source
                await recorder.start(.screen, from: source, in: folder)
                for frame in 0..<10 { source.show(frame); try await source.play(seconds: 0.1) }
                await recorder.stop()
                for name in try names(in: folder) { try FileManager.default.removeItem(at: folder.appending(path: name)) }
                if round % 50 == 49 { sizes.append(footprintMB()) }
            }
            try await Task.sleep(for: .milliseconds(200))
            say("300 recordings: footprint \(sizes), last source released \(last == nil)")
            #expect(last == nil)
        }
    }
}
func footprintMB() -> Double {
    var info = task_vm_info_data_t()
    var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
    let status = withUnsafeMutablePointer(to: &info) { $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) } }
    return status == KERN_SUCCESS ? (Double(info.phys_footprint) / 104_857.6).rounded() / 10 : -1
}

/// Writes real data, because APFS does not store zeros.
private func fill(_ disk: URL, leaving free: Int) {
    var number = 0
    while let space = try? FileManager.default.attributesOfFileSystem(forPath: disk.path)[.systemFreeSize] as? Int, space > free + 100_000, number < 2_000 {
        number += 1
        let size = min(1_000_000, max((space - free) / 2, 50_000))
        let data = Data((0..<size).map { UInt8(truncatingIfNeeded: $0 &* 7919 &+ number) })
        do { try data.write(to: disk.appending(path: "filler\(number)")) } catch { break }
    }
}
