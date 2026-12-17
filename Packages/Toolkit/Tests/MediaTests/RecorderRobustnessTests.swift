@preconcurrency import AVFoundation
import Core
import Testing
@testable import Media

private let voice = CaptureFormat(videoSize: nil, hasAudio: true)
private let screen = CaptureFormat(videoSize: CGSize(width: 320, height: 240), hasAudio: false)
private let both = CaptureFormat(videoSize: CGSize(width: 320, height: 240), hasAudio: true)
private let plenty: @Sendable (URL) -> Int64? = { _ in 1_000_000_000_000 }
func say(_ text: String) { print("MEDIA " + text) }

/// The recorder with incorrect data, quick clicks and devices that stop.
@Suite(.serialized) @MainActor struct RecorderRobustnessTests {
    private func until(_ what: String = "", _ condition: () -> Bool) async throws {
        for _ in 0..<600 where !condition() { try await Task.sleep(for: .milliseconds(10)) }
        #expect(condition(), "\(what)")
    }
    private func saved(_ recorder: Recorder, _ kind: RecordingKind) throws -> URL {
        guard case .saved(let url, _) = recorder.outcomes[kind] else { throw Problem("Not saved: \(String(describing: recorder.outcomes[kind]))") }
        return url
    }

    @Test(arguments: [CMTime.invalid, .indefinite, .positiveInfinity]) func firstFrameWithoutATime(_ time: CMTime) async throws {
        let raw = time == .indefinite ? 0 : time == .positiveInfinity ? 1 : 2
        say("first frame kind \(raw)")
        switch raw {
        case 0: await #expect(processExitsWith: .success) { try await badFirstFrame(.indefinite) }
        case 1: await #expect(processExitsWith: .success) { try await badFirstFrame(.positiveInfinity) }
        default: await #expect(processExitsWith: .success) { try await badFirstFrame(.invalid) }
        }
    }
    @Test func laterFrameWithoutATime() async throws {
        await #expect(processExitsWith: .success) { try await badLaterFrame(.invalid) }
    }
    @Test func soundWithoutATime() async throws {
        await #expect(processExitsWith: .success) { try await badSound(.invalid, first: true) }
        await #expect(processExitsWith: .success) { try await badSound(.invalid, first: false) }
        await #expect(processExitsWith: .success) { try await badSound(.indefinite, first: false) }
    }

    @Test func folderRemovedDuringARecording() async throws {
        try await withFolder { (folder: URL) async throws in
            let inner = folder.appending(path: "Music"), recorder = Recorder(freeSpace: plenty), source = FakeSource(voice)
            await recorder.start(.voice, from: source, in: inner)
            try await source.play(seconds: 3)
            try FileManager.default.removeItem(at: inner)
            try await source.play(seconds: 3)
            recorder.tick()
            await recorder.stop()
            say("folder removed: \(String(describing: recorder.outcomes[.voice]))")
            if case .saved(let url, _) = recorder.outcomes[.voice] { #expect(FileManager.default.fileExists(atPath: url.path), "says saved, but there is no file") }
        }
    }
    @Test func fileMovedOrDeletedDuringARecording() async throws {
        try await withFolder { (folder: URL) async throws in
            for delete in [false, true] {
                let recorder = Recorder(freeSpace: plenty), source = FakeSource(voice)
                await recorder.start(.voice, from: source, in: folder)
                try await source.play(seconds: 2)
                let file = folder.appending(path: try #require(try names(in: folder).first { $0.hasPrefix("Voice") }))
                if delete { try FileManager.default.removeItem(at: file) } else { try FileManager.default.moveItem(at: file, to: folder.appending(path: "Mine.m4a")) }
                try await source.play(seconds: 2)
                await recorder.stop()
                say("file \(delete ? "deleted" : "renamed"): \(String(describing: recorder.outcomes[.voice])) names \(try names(in: folder))")
                if case .saved(let url, _) = recorder.outcomes[.voice] { #expect(FileManager.default.fileExists(atPath: url.path), "says saved, but there is no file, delete: \(delete)") }
            }
        }
    }

    @Test(arguments: [0.5, 5.0, 3_600]) func soundClockJumpsBack(by jump: Double) async throws {
        try await withFolder { (folder: URL) async throws in
            let recorder = Recorder(freeSpace: plenty), source = FakeSource(voice)
            await recorder.start(.voice, from: source, in: folder)
            try await source.play(seconds: 3)
            source.now = source.now - CMTime(seconds: jump, preferredTimescale: 48_000)
            try await source.play(seconds: 4)
            await recorder.stop()
            let length = try await duration(saved(recorder, .voice))
            say("sound jumps back \(jump): \(length) s of 7")
            #expect(length > 6.5)
        }
    }
    @Test func oneSoundFarInTheFuture() async throws {
        try await withFolder { (folder: URL) async throws in
            let recorder = Recorder(freeSpace: plenty), source = FakeSource(voice)
            await recorder.start(.voice, from: source, in: folder)
            try await source.play(seconds: 2)
            let real = source.now
            source.now = real + CMTime(seconds: 60, preferredTimescale: 48_000)
            try await source.play(seconds: 0.1)
            source.now = real + CMTime(seconds: 0.1, preferredTimescale: 48_000)
            try await source.play(seconds: 5)
            await recorder.stop()
            let url = try saved(recorder, .voice)
            let samples = try await sound(url, channels: 1, rate: 48_000)
            let loud = stride(from: 0, to: samples.count - 4_800, by: 4_800).count { loudness(samples[$0..<$0 + 4_800]) > 0.1 }
            say("one sound 60 s ahead: duration \(try await duration(url)), loud \(Double(loud) / 10) s of 7.1")
            #expect(Double(loud) / 10 > 6)
        }
    }
    @Test func oneFrameFarInTheFuture() async throws {
        try await withFolder { (folder: URL) async throws in
            let recorder = Recorder(freeSpace: plenty), source = FakeSource(screen)
            await recorder.start(.screen, from: source, in: folder)
            func show(_ count: Int) async throws {
                for frame in 0..<count {
                    source.show(frame); source.now = source.now + CMTime(value: 1_600, timescale: 48_000)
                    try await Task.sleep(for: .milliseconds(6))
                }
            }
            try await show(30)
            let real = source.now
            source.now = real + CMTime(seconds: 30, preferredTimescale: 48_000)
            source.show(5)
            source.now = real
            try await show(120)
            await recorder.stop()
            let url = try saved(recorder, .screen)
            say("one frame 30 s ahead: \(try await pictures(url).count) frames of 151, duration \(try await duration(url))")
            #expect(try await pictures(url).count > 140)
        }
    }

    /// A microphone with a clock that is a little faster than the clock of the Mac. 500 parts per million for 5 minutes is
    /// the same as 50 ppm for 50 minutes.
    @Test(arguments: [500.0, -500.0]) func microphoneClockIsNotExact(partsPerMillion: Double) async throws {
        try await withFolder { (folder: URL) async throws in
            let file = try RecordingFile(url: folder.appending(path: "a.m4a"), format: voice, kind: .voice) {}
            var time = 1_000.0, phase = 0.0
            for index in 0..<3_000 {
                // A constant tone in 100 ms parts. The time of each part comes from the clock of the Mac.
                let sample = Fixture.sound(from: phase, frames: 4_800, rate: 48_000, channels: 1, clockStart: CMTime(seconds: time - phase, preferredTimescale: 48_000))
                file.append(sample, .audio)
                phase += 0.1
                time += 0.1 * (1 - partsPerMillion / 1_000_000)
                if index % 10 == 0 { try await Task.sleep(for: .milliseconds(15)) }
            }
            _ = await withCheckedContinuation { done in file.finish(at: CMTime(seconds: time, preferredTimescale: 48_000)) { done.resume(returning: "\($0)") } }
            let samples = try await sound(file.url, channels: 1, rate: 48_000)
            var quiet = 0, jumps = 0, run = 0
            for start in stride(from: 9_600, to: samples.count - 9_600, by: 120) {
                if samples[start..<start + 120].map(abs).max()! < 0.1 { quiet += 120; run += 1 } else { if run > 3 { jumps += 1 }; run = 0 }
            }
            let holes = try await gaps(file.url)
            say("mic \(partsPerMillion) ppm holes in the track: \(holes)")
            #expect(holes.isEmpty)
            say("mic \(partsPerMillion) ppm: duration \(Double(samples.count) / 48_000), silent \(Double(quiet) / 48) ms in \(jumps) holes")
            #expect(jumps == 0)
        }
    }

    @Test func microphoneNeverSendsDuringAScreenRecording() async throws {
        try await withFolder { (folder: URL) async throws in
            for soundSeconds in [0, 3] {
                let recorder = Recorder(freeSpace: plenty), source = FakeSource(both)
                await recorder.start(.screen, from: source, in: folder)
                for second in 0..<40 {
                    for frame in 0..<30 {
                        source.show(frame)
                        if second < soundSeconds, frame % 3 == 0 { source.onSample?(Fixture.sound(from: source.now.seconds, frames: 4_800, rate: 48_000, channels: 1), .audio) }
                        source.now = source.now + CMTime(value: 1_600, timescale: 48_000)
                        try await Task.sleep(for: .milliseconds(3))
                    }
                    recorder.tick()
                }
                await recorder.stop()
                let url = try saved(recorder, .screen)
                let shown = try await pictures(url)
                let gap = zip(shown, shown.dropFirst()).map { $1.time - $0.time }.max() ?? 0
                say("sound for \(soundSeconds) s: \(shown.count) frames of 1200, longest gap \(gap), last \(shown.last?.time ?? 0), duration \(try await duration(url))")
                #expect(shown.count > 1_150)
            }
        }
    }

    @Test func buttonsPressedAtRandom() async throws {
        try await withFolder { (folder: URL) async throws in
            let notch = NotchStore(), recorder = Recorder(freeSpace: plenty)
            recorder.notch = notch
            var wrong = 0, stops = 0
            recorder.onPhaseChange = { if case .recording = $0 { stops = 1 } else { stops = 0 } }
            var random = SystemRandomNumberGenerator()
            var sources: [FakeSource] = []
            var tasks: [Task<Void, Never>] = []
            for round in 0..<400 {
                let source = FakeSource(voice)
                sources.append(source)
                if round % 5 == 0 { source.whileAsking = { try? await Task.sleep(for: .milliseconds(3)) } }
                if round % 11 == 0 { source.startError = CaptureProblem(message: "No.") }
                for _ in 0..<Int.random(in: 1...3, using: &random) { tasks.append(Task { await recorder.start(.voice, from: source, in: folder) }) }
                if Bool.random() { try await source.play(seconds: Double(Int.random(in: 0...2)) / 10) }
                for _ in 0..<Int.random(in: 0...3, using: &random) { tasks.append(Task { await recorder.stop() }) }
                if Bool.random() { source.onEnd?(.failed("Gone")) }
                if Bool.random() { try await Task.sleep(for: .milliseconds(Int.random(in: 0...6))) }
                let isRecording = if case .recording = recorder.phase { true } else { false }
                if (notch.topActivity != nil) != isRecording || (stops == 1) != isRecording { wrong += 1 }
            }
            for task in tasks { await task.value }
            await recorder.stop()
            try await until("idle") { recorder.phase == .idle }
            try await Task.sleep(for: .milliseconds(200))
            let started = sources.filter { $0.onSample != nil && $0.startError == nil }
            say("random buttons: \(started.count) started, never stopped \(started.count { $0.stops == 0 }), wrong states \(wrong), files \(try names(in: folder).count)")
            #expect(wrong == 0 && notch.activities.isEmpty)
            #expect(started.allSatisfy { $0.stops > 0 })
            // Each file that stays must play.
            for name in try names(in: folder) { #expect(try await duration(folder.appending(path: name)) > 0, "\(name)") }
        }
    }

    @Test func quitAtEachMoment() async throws {
        try await withFolder { (folder: URL) async throws in
            for moment in 0..<5 {
                let recorder = Recorder(freeSpace: plenty), source = FakeSource(voice)
                if moment == 0 { source.whileAsking = { try? await Task.sleep(for: .milliseconds(200)) } }
                let start = Task { await recorder.start(.voice, from: source, in: folder) }
                if moment > 0 { await start.value } else { try await Task.sleep(for: .milliseconds(50)) }
                if moment > 1 { try await source.play(seconds: 1) }
                if moment == 3 { Task { await recorder.stop() }; await Task.yield() }
                if moment == 4 { let file = try #require(try names(in: folder).last); _ = file; source.onEnd?(.failed("x")) }
                recorder.stopNow()
                let now = recorder.phase
                let empty = try names(in: folder).filter { (try? Data(contentsOf: folder.appending(path: $0)).isEmpty) ?? true }
                say("quit at \(moment): \(now) \(String(describing: recorder.outcomes[.voice])) empty files \(empty.count)")
                #expect(empty.isEmpty)
                await start.value
                await recorder.stop()
            }
            for name in try names(in: folder) { #expect(try await duration(folder.appending(path: name)) > 0, "\(name)") }
        }
    }

    @Test func hungStopKeepsTheFile() async throws {
        // The source reports its end from many threads at the same time.
        try await withFolder { (folder: URL) async throws in
            for _ in 0..<30 {
                let recorder = Recorder(freeSpace: plenty), source = FakeSource(voice)
                await recorder.start(.voice, from: source, in: folder)
                try await source.play(seconds: 0.3)
                let end = try #require(source.onEnd), sample = try #require(source.onSample)
                await withTaskGroup(of: Void.self) { group in
                    for index in 0..<16 {
                        group.addTask { index % 2 == 0 ? end(.failed("Gone \(index)")) : sample(Fixture.sound(from: 1_000.3, frames: 4_800, rate: 48_000, channels: 1), .audio) }
                    }
                    group.addTask { await recorder.stop() }
                }
                try await until("idle") { recorder.phase == .idle }
                #expect(try await duration(saved(recorder, .voice)) > 0.25)
            }
        }
    }

    @Test(arguments: [(1, 8_000.0), (1, 11_025), (2, 22_050), (3, 48_000), (5, 44_100), (7, 48_000), (16, 48_000), (32, 96_000), (2, 192_000), (1, 384_000), (1, 7_350)])
    func microphoneFormats(channels: Int, rate: Double) async throws {
        try await withFolder { (folder: URL) async throws in
            let recorder = Recorder(freeSpace: plenty), source = FakeSource(voice)
            await recorder.start(.voice, from: source, in: folder)
            try await source.play(seconds: 2, rate: rate, channels: channels, loud: [channels - 1])
            await recorder.stop()
            let url = try saved(recorder, .voice), length = try await duration(url)
            #expect(abs(length - 2) < 0.06, "\(length)")
            #expect(try await loudness(sound(url, channels: 1, rate: 48_000)) > 0.3 / Double(channels).squareRoot(), "\(channels) \(rate)")
        }
    }

    @Test func readOnlyFolderSaysWhy() async throws {
        try await withFolder { (folder: URL) async throws in
            let inner = folder.appending(path: "Locked")
            try FileManager.default.createDirectory(at: inner, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o500])
            let recorder = Recorder(freeSpace: plenty)
            await recorder.start(.voice, from: FakeSource(voice), in: inner)
            say("read only folder: \(recorder.phase) \(String(describing: recorder.outcomes[.voice]))")
            #expect(recorder.phase == .idle)
        }
    }
}

private func fileFor(_ format: CaptureFormat) throws -> RecordingFile {
    let url = FileManager.default.temporaryDirectory.appending(path: "attack-\(UUID().uuidString).mov")
    return try RecordingFile(url: url, format: format, kind: .screen) {}
}
private func end(_ file: RecordingFile) async {
    _ = await withCheckedContinuation { done in file.finish(at: CMTime(seconds: 12, preferredTimescale: 600)) { done.resume(returning: "\($0)") } }
    try? FileManager.default.removeItem(at: file.url)
}
private func frame() -> CVPixelBuffer { Fixture.pixelBuffer(CGSize(width: 320, height: 240), brightness: 0.5) }
private func badFirstFrame(_ time: CMTime) async throws {
    let file = try fileFor(screen)
    file.append(Fixture.videoSample(frame(), at: time), .video)
    await end(file)
}
private func badLaterFrame(_ time: CMTime) async throws {
    let file = try fileFor(screen)
    file.append(Fixture.videoSample(frame(), at: CMTime(seconds: 10, preferredTimescale: 600)), .video)
    file.append(Fixture.videoSample(frame(), at: time), .video)
    await end(file)
}
private func badSound(_ time: CMTime, first: Bool) async throws {
    let url = FileManager.default.temporaryDirectory.appending(path: "attack-\(UUID().uuidString).m4a")
    let file = try RecordingFile(url: url, format: voice, kind: .voice) {}
    if !first { file.append(Fixture.sound(from: 10, frames: 4_800, rate: 48_000, channels: 1), .audio) }
    let good = Fixture.sound(from: 10.1, frames: 4_800, rate: 48_000, channels: 1)
    var timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: 48_000), presentationTimeStamp: time, decodeTimeStamp: .invalid)
    var made: CMSampleBuffer?
    let status = CMSampleBufferCreateCopyWithNewTiming(
        allocator: nil, sampleBuffer: good, sampleTimingEntryCount: 1, sampleTimingArray: &timing, sampleBufferOut: &made)
    guard status == noErr, let made else { print("MEDIA cannot make this sample: \(status)"); return }
    print("MEDIA sample valid \(made.isValid), time \(made.presentationTimeStamp)")
    file.append(made, .audio)
    await end(file)
}

/// Places of more than 5 ms where the track has no sound: the time and the length.
private func gaps(_ url: URL) async throws -> [String] {
    let asset = AVURLAsset(url: url)
    let track = try await asset.loadTracks(withMediaType: .audio)[0]
    return try await onOwnThread { _ in
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 48_000])
        reader.add(output)
        reader.startReading()
        var end = 0.0, found: [String] = []
        while let sample = output.copyNextSampleBuffer() {
            let time = sample.presentationTimeStamp.seconds
            if end > 0, abs(time - end) > 0.005 { found.append(String(format: "%.1f s: %.0f ms", time, (time - end) * 1000)) }
            end = time + sample.duration.seconds
        }
        return found
    }
}
