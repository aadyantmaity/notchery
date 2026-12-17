@preconcurrency import AVFoundation
import Core
import Testing
@testable import Media

private let voice = CaptureFormat(videoSize: nil, hasAudio: true)
private let screen = CaptureFormat(videoSize: CGSize(width: 320, height: 240), hasAudio: false)
private let plenty: @Sendable (URL) -> Int64? = { _ in 1_000_000_000_000 }
private let date = Date(timeIntervalSince1970: 1_800_000_000)

@MainActor private func until(_ condition: () -> Bool) async throws {
    for _ in 0..<1_000 where !condition() { try await Task.sleep(for: .milliseconds(10)) }
    #expect(condition())
}

@MainActor private func savedFile(_ recorder: Recorder, _ kind: RecordingKind) throws -> URL {
    guard case .saved(let url, _) = recorder.outcomes[kind] else { throw Problem("Not saved: \(String(describing: recorder.outcomes[kind]))") }
    return url
}

@Suite(.serialized) @MainActor struct RecorderTests {
    @Test func recordsAVoice() async throws {
        try await withFolder { (folder: URL) async throws in
            let recorder = Recorder(clock: { date }, freeSpace: plenty), source = FakeSource(voice)
            await recorder.start(.voice, from: source, in: folder)
            #expect(recorder.phase == .recording(.voice, since: date))
            try await source.play(seconds: 3)
            #expect(recorder.level > 0.4)
            await recorder.stop()
            #expect(recorder.phase == .idle)
            #expect(source.stops == 1)
            let url = try savedFile(recorder, .voice)
            #expect(url.lastPathComponent.hasPrefix("Voice recording 20") && url.pathExtension == "m4a")
            #expect(try await abs(duration(url) - 3) < 0.05)
            #expect(try await loudness(sound(url, channels: 1, rate: 48_000)) > 0.3)
        }
    }

    /// Microphones are different, and the format changes when the user connects headphones during a recording.
    @Test func copesWithAnyMicrophoneFormat() async throws {
        try await withFolder { (folder: URL) async throws in
            let recorder = Recorder(freeSpace: plenty), source = FakeSource(voice)
            await recorder.start(.voice, from: source, in: folder)
            try await source.play(seconds: 1, rate: 44_100, channels: 2)
            try await source.play(seconds: 1, rate: 16_000, channels: 1)
            try await source.play(seconds: 1, rate: 48_000, channels: 8, loud: [5])
            try await source.play(seconds: 1, rate: 96_000, channels: 4)
            await recorder.stop()
            let url = try savedFile(recorder, .voice)
            #expect(try await abs(duration(url) - 4) < 0.1)
            let samples = try await sound(url, channels: 1, rate: 48_000)
            for second in 0..<4 { #expect(loudness(samples[(second * 48_000 + 5_000)..<(second * 48_000 + 43_000)]) > 0.1, "second \(second)") }
        }
    }

    @Test func resampledSoundHasNoGaps() async throws {
        try await withFolder { (folder: URL) async throws in
            let recorder = Recorder(freeSpace: plenty), source = FakeSource(voice)
            await recorder.start(.voice, from: source, in: folder)
            try await source.play(seconds: 3, rate: 44_100)
            await recorder.stop()
            let samples = try await sound(savedFile(recorder, .voice), channels: 1, rate: 48_000)
            // Each part that is longer than one wave of 440 Hz has a peak, if no sound is missing.
            let quietest = stride(from: 4_800, to: samples.count - 9_600, by: 120).map { start in samples[start..<start + 120].map(abs).max()! }.min()!
            #expect(quietest > 0.4)
        }
    }

    @Test func recordsAScreenThatStandsStill() async throws {
        try await withFolder { (folder: URL) async throws in
            let recorder = Recorder(freeSpace: plenty), source = FakeSource(CaptureFormat(videoSize: CGSize(width: 320, height: 240), hasAudio: true))
            await recorder.start(.screen, from: source, in: folder)
            source.show(10)
            // One picture, then only sound.
            for _ in 0..<5 {
                try await source.play(seconds: 1)
                recorder.tick()
            }
            await recorder.stop()
            let url = try savedFile(recorder, .screen)
            #expect(url.lastPathComponent.hasPrefix("Screen recording 20") && url.pathExtension == "mov")
            let facts = try await MediaFacts.load(url)
            #expect(abs(facts.duration - 5) < 0.1)
            #expect(facts.isH264 && facts.hasAudio && facts.size == CGSize(width: 320, height: 240))
            let video = try await AVURLAsset(url: url).loadTracks(withMediaType: .video)[0].load(.timeRange)
            #expect(abs(video.duration.seconds - 5) < 0.1)
            #expect(try await loudness(sound(url, channels: 1, rate: 48_000)) > 0.3)
        }
    }

    /// The data on the disk at a moment is the data that stays after a crash.
    @Test(arguments: RecordingKind.allCases)
    func aCrashLosesOnlyTheLastMoments(kind: RecordingKind) async throws {
        try await withFolder { (folder: URL) async throws in
            let recorder = Recorder(freeSpace: plenty), source = FakeSource(kind == .voice ? voice : screen)
            await recorder.start(kind, from: source, in: folder)
            for second in 0..<6 {
                if kind == .screen { source.show(second) }
                try await source.play(seconds: 1)
                recorder.tick()
            }
            try await Task.sleep(for: .milliseconds(300))
            let name = try #require(try names(in: folder).first { $0.hasSuffix(kind.fileExtension) })
            let copy = folder.appending(path: "After the crash.\(kind.fileExtension)")
            try FileManager.default.copyItem(at: folder.appending(path: name), to: copy)
            let left = try await duration(copy)
            #expect(left >= 3.5, "only \(left) seconds were on disk")
            await recorder.stop()
            #expect(try await abs(duration(savedFile(recorder, kind)) - 6) < 0.1)
        }
    }

    @Test func quittingFinishesTheFile() async throws {
        try await withFolder { (folder: URL) async throws in
            let recorder = Recorder(freeSpace: plenty), source = FakeSource(voice)
            await recorder.start(.voice, from: source, in: folder)
            try await source.play(seconds: 2)
            recorder.stopNow()
            // No other code runs between the two lines, the same as when the app quits.
            let file = try AVAudioFile(forReading: savedFile(recorder, .voice))
            #expect(abs(Double(file.length) / file.fileFormat.sampleRate - 2) < 0.05)
            #expect(recorder.phase == .idle)
        }
    }

    @Test func showsARedSymbolAndTheTimeInTheNotch() async throws {
        try await withFolder { (folder: URL) async throws in
            nonisolated(unsafe) var now = date
            let notch = NotchStore(), recorder = Recorder(clock: { now }, freeSpace: plenty), source = FakeSource(screen)
            recorder.notch = notch
            var phases: [Recorder.Phase] = []
            recorder.onPhaseChange = { phases.append($0) }
            notch.show(NotchActivity(id: "agents", icon: .spinner, text: "2", label: "", priority: 10))
            await recorder.start(.screen, from: source, in: folder)
            source.show(1)
            #expect(notch.topActivity == NotchActivity(
                id: "recording", icon: .symbol("record.circle.fill"), tint: .red, text: "0:00", label: "Recording the screen", priority: 100, toolID: "screen-recorder"))
            now += 42
            recorder.tick()
            #expect(notch.topActivity?.text == "0:42")
            await recorder.stop()
            #expect(notch.topActivity?.id == "agents")
            #expect(phases == [.starting(.screen), .recording(.screen, since: date), .saving(.screen), .idle])
        }
    }

    @Test func timeGoesOnByItself() async throws {
        try await withFolder { (folder: URL) async throws in
            let notch = NotchStore(), recorder = Recorder(freeSpace: plenty)
            recorder.notch = notch
            await recorder.start(.voice, from: FakeSource(voice), in: folder)
            try await until { notch.topActivity?.text == "0:01" }
            await recorder.stop()
        }
    }

    @Test func refusalExplainsHowToFixIt() async throws {
        try await withFolder { (folder: URL) async throws in
            let recorder = Recorder(freeSpace: plenty), source = FakeSource(voice)
            source.refusal = .microphoneRefused
            await recorder.start(.voice, from: source, in: folder)
            #expect(recorder.phase == .idle)
            #expect(recorder.outcomes[.voice] == .failed(CaptureProblem.microphoneRefused.message, page: .microphone))
            #expect(try names(in: folder) == [])
            // The next try has no data from the previous try.
            source.refusal = nil
            await recorder.start(.voice, from: source, in: folder)
            #expect(recorder.outcomes[.voice] == nil)
            await recorder.stop()
        }
        #expect(PrivacyPage.microphone.url != nil && PrivacyPage.screen.url != nil)
    }

    @Test func cancelWhileMacOSAsks() async throws {
        try await withFolder { (folder: URL) async throws in
            let recorder = Recorder(freeSpace: plenty), source = FakeSource(voice)
            source.whileAsking = { await recorder.stop() }
            await recorder.start(.voice, from: source, in: folder)
            #expect(recorder.phase == .idle)
            #expect(source.onSample == nil)
            #expect(try names(in: folder) == [])
        }
    }

    @Test func aFailedStartLeavesNothing() async throws {
        try await withFolder { (folder: URL) async throws in
            let recorder = Recorder(freeSpace: plenty), source = FakeSource(screen)
            source.startError = CaptureProblem(message: "No.")
            await recorder.start(.screen, from: source, in: folder)
            #expect(recorder.outcomes[.screen] == .failed("No.", page: nil))
            #expect(try names(in: folder) == [])
        }
    }

    @Test func stoppingBeforeAnythingArrivesLeavesNothing() async throws {
        try await withFolder { (folder: URL) async throws in
            let recorder = Recorder(freeSpace: plenty)
            await recorder.start(.screen, from: FakeSource(screen), in: folder)
            await recorder.stop()
            #expect(recorder.outcomes[.screen] == .failed("Nothing was recorded.", page: nil))
            #expect(try names(in: folder) == [])
        }
    }

    @Test func savesWhenTheSourceEndsByItself() async throws {
        try await withFolder { (folder: URL) async throws in
            let recorder = Recorder(freeSpace: plenty), source = FakeSource(voice)
            await recorder.start(.voice, from: source, in: folder)
            try await source.play(seconds: 1)
            source.onEnd?(.failed("AirPods was disconnected."))
            try await until { recorder.phase == .idle }
            guard case .saved(let url, let note) = recorder.outcomes[.voice] else { Issue.record("Not saved"); return }
            #expect(note == "AirPods was disconnected.")
            #expect(try await abs(duration(url) - 1) < 0.05)

            await recorder.start(.voice, from: source, in: folder)
            try await source.play(seconds: 1)
            source.onEnd?(.stoppedElsewhere)
            try await until { recorder.phase == .idle }
            guard case .saved(_, nil) = recorder.outcomes[.voice] else { Issue.record("Should have no note"); return }
        }
    }

    @Test func stopsBeforeTheDiskIsFull() async throws {
        try await withFolder { (folder: URL) async throws in
            nonisolated(unsafe) var free: Int64 = 1_000_000_000
            let recorder = Recorder(freeSpace: { _ in free }), source = FakeSource(voice)
            await recorder.start(.voice, from: source, in: folder)
            try await source.play(seconds: 1)
            free = 50_000_000
            recorder.tick()
            try await until { recorder.phase == .idle }
            guard case .saved(let url, let note) = recorder.outcomes[.voice] else { Issue.record("Not saved"); return }
            #expect(note == "Stopped because the disk is almost full.")
            #expect(try await abs(duration(url) - 1) < 0.05)

            await recorder.start(.voice, from: source, in: folder)
            #expect(recorder.outcomes[.voice] == .failed("The disk is almost full. Make some room before recording.", page: nil))
        }
    }

    @Test func onlyOneRecordingAtATime() async throws {
        try await withFolder { (folder: URL) async throws in
            let recorder = Recorder(freeSpace: plenty), first = FakeSource(voice), second = FakeSource(screen)
            await recorder.start(.voice, from: first, in: folder)
            await recorder.start(.screen, from: second, in: folder)
            #expect(second.onSample == nil)
            #expect(recorder.phase.kind == .voice)
            await recorder.stop()
        }
    }

    @Test func neverRecordsOverAFile() async throws {
        try await withFolder { (folder: URL) async throws in
            let first = Recorder.newFile(.voice, in: folder, at: date)
            try Data("mine".utf8).write(to: first)
            let second = Recorder.newFile(.voice, in: folder, at: date)
            #expect(second.lastPathComponent == first.deletingPathExtension().lastPathComponent + " 2.m4a")
            #expect(throws: CocoaError.self) { try RecordingFile(url: first, format: voice, kind: .voice) {} }
            #expect(try Data(contentsOf: first) == Data("mine".utf8))
        }
    }
}

@Test func areaIsMeasuredFromTheTopLeft() {
    let screen = CGRect(x: 1_000, y: -200, width: 1_440, height: 900)
    #expect(ScreenGeometry.area(CGRect(x: 1_100, y: 500, width: 300, height: 100), onScreen: screen) == CGRect(x: 100, y: 100, width: 300, height: 100))
    // This does not include the area outside the display.
    #expect(ScreenGeometry.area(CGRect(x: 900, y: 600, width: 300, height: 400), onScreen: screen) == CGRect(x: 0, y: 0, width: 200, height: 100))
}

@Test func videoSizesAreEven() {
    #expect(ScreenGeometry.pixels(CGSize(width: 301, height: 200.5), scale: 1) == CGSize(width: 300, height: 200))
    #expect(ScreenGeometry.pixels(CGSize(width: 1512, height: 982), scale: 2) == CGSize(width: 3024, height: 1964))
}

@Test func largeDisplaysUseHEVC() {
    func codec(_ width: Int, _ height: Int) -> AVVideoCodecType? {
        RecordingFile.videoSettings(CGSize(width: width, height: height))[AVVideoCodecKey] as? AVVideoCodecType
    }
    #expect(codec(3024, 1964) == .h264)
    #expect(codec(5120, 2880) == .hevc)
    #expect(codec(2880, 5120) == .hevc)
}

@Test func listsOnlyWindowsWorthRecording() {
    func window(_ id: CGWindowID, app: String = "Safari", layer: Int = 0, process: pid_t = 5, height: CGFloat = 600) -> WindowChoice {
        WindowChoice(id: id, app: app, title: "", size: CGSize(width: 800, height: height), layer: layer, processID: process)
    }
    let windows = [window(1), window(2, layer: 25), window(3, process: 99), window(4, height: 20), window(5, app: ""), window(6)]
    #expect(WindowChoice.useful(windows, ownProcess: 99).map(\.id) == [1, 6])
}
