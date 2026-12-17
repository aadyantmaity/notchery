@preconcurrency import AVFoundation
import Core
import Testing
@testable import Media

private let context = FileJobContext()

// MARK: Video converter

@Test(arguments: [
    (VideoContainer.mp4, VideoCodec.h264), (.mp4, .hevc), (.mov, .h264), (.mov, .hevc),
])
func convertsToEveryFormat(container: VideoContainer, codec: VideoCodec) async throws {
    try await withFolder { (folder: URL) async throws in
        let source = folder.appending(path: "Clip.mov")
        try await Fixture(fps: 24_000 / 1_001, transform: CGAffineTransform(rotationAngle: .pi / 2)).write(to: source)
        let before = try Data(contentsOf: source)
        let made = try await VideoConverter.convert(source, .init(container: container, codec: codec), context: context)

        #expect(made.lastPathComponent == (container == .mp4 ? "Clip.mp4" : "Clip converted.mov"))
        #expect(try Data(contentsOf: source) == before)
        let facts = try await MediaFacts.load(made)
        #expect(codec == .h264 ? facts.isH264 : facts.isHEVC)
        // 320 by 240, turned to its side.
        #expect(facts.size == CGSize(width: 240, height: 320))
        #expect(abs(facts.frameRate - 23.976) < 0.05)
        #expect(facts.audioCodecs.count == 1)
        #expect(abs(facts.duration - 2) < 0.05)
        #expect(try await pictures(made).count == 48)
        #expect(try await loudness(sound(made, channels: 1, rate: 44_100)) > 0.3)
        #expect(try await VideoConverter.losses(from: .load(source), to: facts) == [])
    }
}

@Test func keepsHDRInHEVCAndSaysWhenItIsLost() async throws {
    try await withFolder { (folder: URL) async throws in
        let source = folder.appending(path: "HDR.mov")
        try await Fixture(video: .hevc, isHDR: true).write(to: source)
        let before = try await MediaFacts.load(source)
        #expect(before.isHDR)
        #expect(VideoConverter.expectedLosses(before, .init(codec: .h264)).count == 1)
        #expect(VideoConverter.expectedLosses(before, .init(codec: .hevc)) == [])

        let hevc = try await MediaFacts.load(VideoConverter.convert(source, .init(codec: .hevc), context: context))
        #expect(hevc.isHDR)
        let h264 = try await MediaFacts.load(VideoConverter.convert(source, .init(container: .mov, codec: .h264), context: context))
        #expect(!h264.isHDR)
        #expect(VideoConverter.losses(from: before, to: h264) == ["HDR became standard color"])
    }
}

@Test func keepsHighFrameRatesAndEveryAudioTrack() async throws {
    try await withFolder { (folder: URL) async throws in
        let source = folder.appending(path: "Fast.mov")
        try await Fixture(fps: 120, audioTracks: 2).write(to: source)
        let facts = try await MediaFacts.load(VideoConverter.convert(source, .init(codec: .hevc), context: context))
        #expect(abs(facts.frameRate - 120) < 0.5)
        #expect(facts.audioCodecs.count == 2)
    }
}

@Test func uncompressedSoundBecomesAACInMP4() async throws {
    try await withFolder { (folder: URL) async throws in
        let source = folder.appending(path: "Camera.mov")
        try await Fixture(audioFormat: kAudioFormatLinearPCM).write(to: source)
        let facts = try await MediaFacts.load(VideoConverter.convert(source, .init(), context: context))
        #expect(facts.audioCodecs == [MediaFacts.fourCC("aac ")])
        #expect(facts.isH264)
    }
}

@Test func saysWhenAVeryLargeVideoGetsSmaller() async throws {
    try await withFolder { (folder: URL) async throws in
        let source = folder.appending(path: "Large.mov")
        try await Fixture(size: .init(width: 5120, height: 2880), seconds: 0.2, video: .hevc, audioTracks: 0).write(to: source)
        let before = try await MediaFacts.load(source)
        let after = try await MediaFacts.load(VideoConverter.convert(source, .init(), context: context))
        #expect(VideoConverter.losses(from: before, to: after) == ["size went from 5120×2880 to 3840×2160"])
    }
}

@Test func neverReplacesAFile() async throws {
    try await withFolder { (folder: URL) async throws in
        let source = folder.appending(path: "Clip.mov"), taken = folder.appending(path: "Clip.mp4")
        try await Fixture(seconds: 0.5).write(to: source)
        try Data("mine".utf8).write(to: taken)
        let made = try await VideoConverter.convert(source, .init(), context: context)
        #expect(made.lastPathComponent == "Clip 2.mp4")
        #expect(try Data(contentsOf: taken) == Data("mine".utf8))
    }
}

@Test func explainsFilesItCannotRead() async throws {
    try await withFolder { (folder: URL) async throws in
        let mkv = folder.appending(path: "Film.mkv"), broken = folder.appending(path: "Broken.mp4")
        try Data(repeating: 7, count: 5_000).write(to: mkv)
        try Data(repeating: 7, count: 5_000).write(to: broken)
        await #expect(throws: MediaAsset.unreadable(mkv)) { try await VideoConverter.convert(mkv, .init(), context: context) }
        #expect(MediaAsset.unreadable(mkv).message.contains("cannot read MKV"))
        await #expect(throws: MediaAsset.unreadable(broken)) { try await MP3Converter.convert(broken, kilobits: 192, context: context) }
        let missing = folder.appending(path: "Gone.mov")
        await #expect(throws: Problem("The file is no longer there.")) { try await VideoConverter.convert(missing, .init(), context: context) }
        #expect(try names(in: folder) == ["Broken.mp4", "Film.mkv"])
    }
}

@Test func soundAloneIsNotAVideo() async throws {
    try await withFolder { (folder: URL) async throws in
        let source = folder.appending(path: "Song.m4a")
        try await Fixture(seconds: 0.5, video: nil, fileType: .m4a).write(to: source)
        await #expect(throws: Problem("This file has no video in it.")) { try await VideoConverter.convert(source, .init(), context: context) }
    }
}

@Test @MainActor func cancelLeavesNothingBehind() async throws {
    try await withFolder { (folder: URL) async throws in
        let source = folder.appending(path: "Long.mov")
        try await Fixture(size: .init(width: 1280, height: 720), seconds: 20).write(to: source)
        for work in [
            { @Sendable in try await VideoConverter.convert(source, .init(codec: .hevc), context: $0) },
            { @Sendable (context: FileJobContext) in try await MP3Converter.convert(source, kilobits: 320, context: context) },
        ] {
            let job = FileJob()
            job.run { [try await work($0)] }
            try await Task.sleep(for: .milliseconds(60))
            job.cancel()
            while job.isRunning { try await Task.sleep(for: .milliseconds(5)) }
            #expect(job.state == .cancelled)
            #expect(try names(in: folder) == ["Long.mov"])
        }
    }
}

@Test func oneBadFileDoesNotStopTheRest() async throws {
    try await withFolder { (folder: URL) async throws in
        let good = folder.appending(path: "Good.mov"), bad = folder.appending(path: "Bad.mov")
        try await Fixture(seconds: 0.5).write(to: good)
        try Data("no".utf8).write(to: bad)
        let error = await #expect(throws: Problem.self) {
            try await context.each([bad, good]) { try await VideoConverter.convert($0, .init(), context: $1) }
        }
        #expect(error?.message.hasPrefix("1 of 2 saved. Bad.mov: ") == true)
        #expect(FileManager.default.fileExists(atPath: folder.appending(path: "Good.mp4").path))
    }
}

// MARK: MP3

@Test func mp3SampleRates() {
    #expect([8_000, 44_100, 48_000, 88_200, 96_000, 176_400, 192_000, 22_000, 37_800, 4_000].map { MP3Encoder.sampleRate(for: Double($0)) }
        == [8_000, 44_100, 48_000, 44_100, 48_000, 44_100, 48_000, 22_050, 44_100, 8_000])
}

/// The number of samples that players use to play without gaps. It is all frames without the silence from the
/// encoder.
private func lengthInHeader(_ url: URL, samplesPerFrame: Int) throws -> Int? {
    let data = try Data(contentsOf: url)
    guard let tag = data.range(of: Data("Info".utf8))?.lowerBound else { return nil }
    let frames = data[(tag + 8)..<(tag + 12)].reduce(0) { $0 << 8 | Int($1) }
    let extra = data[(tag + 141)..<(tag + 144)].reduce(0) { $0 << 8 | Int($1) }
    return frames * samplesPerFrame - (extra >> 12) - (extra & 0xFFF)
}

@Test(arguments: [
    (44_100.0, 1, 128), (48_000, 2, 320), (96_000, 2, 192), (88_200, 1, 256), (22_050, 1, 192), (8_000, 1, 320), (48_000, 6, 192),
])
func mp3HasTheRightLengthAndSound(rate: Double, channels: Int, kilobits: Int) async throws {
    try await withFolder { (folder: URL) async throws in
        let source = folder.appending(path: "Film.mov")
        try await Fixture(
            seconds: 3.3, video: nil, channels: channels, rate: rate,
            audioFormat: channels > 2 ? kAudioFormatMPEG4AAC : kAudioFormatLinearPCM).write(to: source)
        let made = try await MP3Converter.convert(source, kilobits: kilobits, context: context)
        #expect(made.lastPathComponent == "Film.mp3")
        let length = try #require(try lengthInHeader(made, samplesPerFrame: MP3Encoder.sampleRate(for: rate) >= 32_000 ? 1_152 : 576))
        #expect(abs(Double(length) - 3.3 * Double(MP3Encoder.sampleRate(for: rate))) <= (rate == 88_200 || rate == 96_000 ? 10 : 1))
        // At some rates, the decoder of Apple has an error of a maximum of one frame.
        #expect(try await abs(duration(made) - 3.3) < 0.03)
        let track = try await AVURLAsset(url: made).loadTracks(withMediaType: .audio)[0]
        let format = try #require(try await track.load(.formatDescriptions)[0].audioStreamBasicDescription)
        #expect(format.mFormatID == kAudioFormatMPEGLayer3)
        #expect(Int(format.mSampleRate) == MP3Encoder.sampleRate(for: rate))
        #expect(format.mChannelsPerFrame == (channels == 1 ? 1 : 2))
        #expect(try await loudness(sound(made, channels: 1, rate: 44_100)) > 0.3)
        if rate == 48_000, channels == 2 {
            // 3.3 seconds at 320 kilobits.
            #expect(try abs(Double(Data(contentsOf: made).count) - 132_000) < 4_000)
        }
    }
}

@Test func surroundKeepsTheVoicesInTheCenter() async throws {
    try await withFolder { (folder: URL) async throws in
        let source = folder.appending(path: "Film.mov")
        try await Fixture(channels: 6, rate: 48_000, loudChannels: [2]).write(to: source)
        let samples = try await sound(MP3Converter.convert(source, kilobits: 192, context: context), channels: 2, rate: 48_000)
        for side in 0..<2 { #expect(loudness(stride(from: side, to: samples.count, by: 2).map { samples[$0] }) > 0.2) }
    }
}

@Test func soundThatStartsLateStaysLate() async throws {
    try await withFolder { (folder: URL) async throws in
        let source = folder.appending(path: "Late.mov")
        try await Fixture(seconds: 3, audioStart: 1).write(to: source)
        let made = try await MP3Converter.convert(source, kilobits: 192, context: context)
        #expect(try await abs(duration(made) - 3) < 0.05)
        let samples = try await sound(made, channels: 1, rate: 44_100)
        #expect(loudness(samples[0..<40_000]) < 0.01)
        #expect(loudness(samples[50_000..<120_000]) > 0.3)
    }
}

@Test func mp3KeepsTitleAndArtist() async throws {
    func item(_ id: AVMetadataIdentifier, _ value: String) -> AVMetadataItem {
        let item = AVMutableMetadataItem()
        item.identifier = id
        item.value = value as NSString
        item.extendedLanguageTag = "und"
        return item
    }
    try await withFolder { (folder: URL) async throws in
        let source = folder.appending(path: "Song.m4a")
        try await Fixture(video: nil, fileType: .m4a, metadata: [
            item(.commonIdentifierTitle, "Überraschung 東京 🎵"), item(.commonIdentifierArtist, "Björk"),
        ]).write(to: source)
        let made = try await MP3Converter.convert(source, kilobits: 192, context: context)
        let tags = try await MP3Converter.tags(of: AVURLAsset(url: made))
        #expect(tags == MediaTags(title: "Überraschung 東京 🎵", artist: "Björk"))
        #expect(try await abs(duration(made) - 2) < 0.03)
    }
}

@Test func saysWhenThereIsNoSound() async throws {
    try await withFolder { (folder: URL) async throws in
        let source = folder.appending(path: "Silent.mov")
        try await Fixture(seconds: 0.5, audioTracks: 0).write(to: source)
        let error = await #expect(throws: Problem.self) { try await MP3Converter.convert(source, kilobits: 192, context: context) }
        #expect(error?.message.hasPrefix("There is no sound") == true)
        #expect(try names(in: folder) == ["Silent.mov"])
    }
}

// MARK: Trim

@Test func fastTrimStartsAtAKeyframeAndSaysSo() async throws {
    try await withFolder { (folder: URL) async throws in
        let source = folder.appending(path: "Clip.mp4")
        try await Fixture(seconds: 6, keyframeEvery: 60, fileType: .mp4).write(to: source)
        let asset = try await MediaAsset.open(source), facts = try await MediaFacts.load(asset)
        let moved = try await Trimmer.plan(asset, facts, start: 2.5, end: 5, exact: false)
        #expect(moved.isMoved && moved.method == .copy)
        #expect(abs(moved.start - 2) < 0.001)
        #expect(moved.note?.contains("0:02.000") == true)
        let onKeyframe = try await Trimmer.plan(asset, facts, start: 2, end: 5, exact: true)
        #expect(!onKeyframe.isMoved && onKeyframe.method == .copy)

        let made = try await Trimmer.trim(source, start: 2.5, end: 5, exact: false, context: context)
        #expect(made.lastPathComponent == "Clip trimmed.mp4")
        #expect(try await abs(duration(made) - 3) < 0.05)
        let shown = try await pictures(made)
        // Frame 60 looks like frame 0.
        #expect(abs(shown[0].frame) < 1)
    }
}

@Test(arguments: [false, true])
func exactTrimStartsAtTheFrameAskedFor(isHDR: Bool) async throws {
    try await withFolder { (folder: URL) async throws in
        let source = folder.appending(path: "Clip.mov")
        try await Fixture(seconds: 6, video: isHDR ? .hevc : .h264, isHDR: isHDR, keyframeEvery: 60).write(to: source)
        let made = try await Trimmer.trim(source, start: 2.5, end: 5, exact: true, context: context)
        let facts = try await MediaFacts.load(made)
        #expect(abs(facts.duration - 2.5) < 0.05)
        #expect(facts.isHDR == isHDR)
        #expect(abs(facts.frameRate - 30) < 0.1)
        let shown = try await pictures(made)
        #expect(shown.count == 75)
        #expect(abs(shown[0].time) < 0.001)
        if !isHDR { #expect(abs(shown[0].frame - 15) < 1.5) }
        // This encodes the video again. Thus the file does not contain hidden data from before the cut.
        let cursor = try #require(try await AVURLAsset(url: made).loadTracks(withMediaType: .video)[0].makeSampleCursorAtFirstSampleInDecodeOrder())
        #expect(cursor.currentSampleSyncInfo.sampleIsFullSync.boolValue)
        #expect(try await loudness(sound(made, channels: 1, rate: 44_100)) > 0.3)
    }
}

@Test(arguments: ["wav", "m4a", "mp3", "flac", "aiff"])
func trimsSound(ext: String) async throws {
    try await withFolder { (folder: URL) async throws in
        let wave = folder.appending(path: "Sound.wav"), source = folder.appending(path: "Sound.\(ext)")
        switch ext {
        case "wav": try await Fixture(seconds: 4, video: nil, fileType: .wav, audioFormat: kAudioFormatLinearPCM).write(to: wave)
        case "aiff", "flac":
            try await Fixture(seconds: 4, video: nil, fileType: .wav, audioFormat: kAudioFormatLinearPCM).write(to: wave)
            let input = try AVAudioFile(forReading: wave)
            var settings = input.fileFormat.settings
            if ext == "flac" { settings[AVFormatIDKey] = kAudioFormatFLAC } else { settings[AVLinearPCMIsBigEndianKey] = true }
            let output = try AVAudioFile(forWriting: source, settings: settings)
            let buffer = try #require(AVAudioPCMBuffer(pcmFormat: input.processingFormat, frameCapacity: AVAudioFrameCount(input.length)))
            try input.read(into: buffer)
            try output.write(from: buffer)
        case "m4a": try await Fixture(seconds: 4, video: nil, fileType: .m4a).write(to: source)
        default:
            let m4a = folder.appending(path: "Sound.m4a")
            try await Fixture(seconds: 4, video: nil, fileType: .m4a).write(to: m4a)
            _ = try await MP3Converter.convert(m4a, kilobits: 128, context: context)
        }
        let made = try await Trimmer.trim(source, start: 1.234, end: 3.1, exact: false, context: context)
        #expect(made.lastPathComponent == "Sound trimmed.\(ext)")
        #expect(try await abs(duration(made) - 1.866) < 0.03)
        let cut = try await sound(made, channels: 1, rate: 44_100)
        #expect(loudness(cut) > 0.3)
        if ext != "m4a", ext != "mp3" {
            // This is lossless. Thus the samples must be the same.
            let whole = try await sound(source, channels: 1, rate: 44_100)
            let first = Int((1.234 * 44_100).rounded())
            #expect(Array(cut.prefix(5_000)) == Array(whole[first..<first + 5_000]))
        }
    }
}

@Test func refusesTimesThatMakeNoSense() async throws {
    try await withFolder { (folder: URL) async throws in
        let source = folder.appending(path: "Clip.mov")
        try await Fixture(seconds: 1).write(to: source)
        for (start, end) in [(0.5, 0.5), (0.8, 0.2), (3, 4)] {
            await #expect(throws: Problem.self) { try await Trimmer.trim(source, start: start, end: end, exact: false, context: context) }
        }
        #expect(try names(in: folder) == ["Clip.mov"])
    }
}

@Test func timesAreReadAndWritten() {
    #expect(MediaTime.parse("1:02.5") == 62.5)
    #expect(MediaTime.parse(" 62,5 ") == 62.5)
    #expect(MediaTime.parse("1:00:02.250") == 3602.25)
    for wrong in ["", "abc", "1:", "1:75", "-3", "1:2:3:4", "1.5:20", "nan", "1e3"] { #expect(MediaTime.parse(wrong) == nil, "\(wrong)") }
    #expect(MediaTime.exact(62.5) == "1:02.500")
    #expect(MediaTime.exact(59.9996) == "1:00.000")
    #expect(MediaTime.exact(3602.25) == "1:00:02.250")
    #expect(MediaTime.short(42) == "0:42")
    #expect(MediaTime.short(3599) == "59:59")
    #expect(MediaTime.short(3720) == "1h02m")
}
