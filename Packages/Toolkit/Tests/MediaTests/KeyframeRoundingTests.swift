@preconcurrency import AVFoundation
import Core
import Testing
@testable import Media

private let plenty: @Sendable (URL) -> Int64? = { _ in 1_000_000_000_000 }

/// Times that are not exact.
@Suite(.serialized) @MainActor struct KeyframeRoundingTests {
    /// 8.3333 s is 8.333 in the field. This is before the keyframe, thus the app uses the keyframe before it.
    @Test(arguments: [30.0, 60, 24_000.0 / 1001]) func startAtAKeyframeTypedInMilliseconds(rate: Double) async throws {
        try await withFolder { (folder: URL) async throws in
            let source = folder.appending(path: "Film.mov"), every = rate < 24 ? 50 : rate == 60 ? 500 : 250
            let key = Double(every) / rate
            try await Fixture(size: .init(width: 160, height: 120), fps: rate, seconds: key * 1.5, keyframeEvery: every, audioTracks: 0).write(to: source)
            let asset = AVURLAsset(url: source)
            let facts = try await MediaFacts.load(asset)
            let found = try #require(try await Trimmer.keyframe(atOrBefore: key + 0.001, in: asset))
            try #require(abs(found - key) < 0.000_2)
            let typed = try #require(MediaTime.parse(MediaTime.exact(key)))
            let exact = try await Trimmer.plan(asset, facts, start: typed, end: typed + 1, exact: true)
            #expect(exact.method == .copy, "a needless encode")
            let fast = try await Trimmer.plan(asset, facts, start: typed, end: typed + 1, exact: false)
            #expect(fast.start > key - 0.005, "starts \(key - fast.start) s too early")
        }
    }

    /// The microphone sends nothing for five minutes, then it continues. The writer is not ready for so much silence at
    /// one time, thus the new sound is lost until the silence is complete.
    @Test func soundAfterALongPause() async throws {
        try await withFolder { (folder: URL) async throws in
            let recorder = Recorder(freeSpace: plenty), source = FakeSource(CaptureFormat(videoSize: nil, hasAudio: true))
            await recorder.start(.voice, from: source, in: folder)
            try await source.play(seconds: 3)
            source.now = source.now + CMTime(value: 300, timescale: 1)
            for _ in 0..<80 { try await source.play(seconds: 0.1); try await Task.sleep(for: .milliseconds(96)) }
            await recorder.stop()
            guard case .saved(let url, _) = recorder.outcomes[.voice] else { Issue.record("not saved"); return }
            let samples = try await sound(url, channels: 1, rate: 48_000)
            let loud = stride(from: 5 * 48_000, to: samples.count - 4_800, by: 4_800).count { loudness(samples[$0..<$0 + 4_800]) > 0.1 }
            #expect(loud >= 75, "\(Double(loud) / 10) s of 8 s")
        }
    }

    /// Only the first sample has an old time.
    @Test(arguments: [RecordingKind.voice, .screen]) func firstSampleIsTooOld(_ kind: RecordingKind) async throws {
        try await withFolder { (folder: URL) async throws in
            let recorder = Recorder(freeSpace: plenty)
            let source = FakeSource(CaptureFormat(videoSize: kind == .screen ? CGSize(width: 320, height: 240) : nil, hasAudio: kind == .voice))
            await recorder.start(kind, from: source, in: folder)
            func play(_ count: Int) async throws {
                for index in 0..<count {
                    if kind == .voice { try await source.play(seconds: 0.1); continue }
                    source.show(index)
                    source.now = source.now + CMTime(value: 4_800, timescale: 48_000)
                    try await Task.sleep(for: .milliseconds(4))
                }
            }
            let real = source.now
            source.now = real - CMTime(value: 500, timescale: 1)
            try await play(1)
            source.now = real
            try await play(40)
            await recorder.stop()
            guard case .saved(let url, _) = recorder.outcomes[kind] else { Issue.record("not saved"); return }
            let length = try await duration(url)
            #expect(length < 10, "\(length) s for 4 s")
        }
    }

    /// The other tools say that the folder is read-only. The recorder says "Cannot create file".
    @Test func readOnlyFolderIsClear() async throws {
        try await withFolder { (folder: URL) async throws in
            let locked = folder.appending(path: "Locked")
            try FileManager.default.createDirectory(at: locked, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o500])
            let recorder = Recorder(freeSpace: plenty)
            await recorder.start(.voice, from: FakeSource(CaptureFormat(videoSize: nil, hasAudio: true)), in: locked)
            guard case .failed(let message, _) = recorder.outcomes[.voice] else { Issue.record("no error"); return }
            #expect(message.contains("read-only"), "\(message)")
        }
    }
}
