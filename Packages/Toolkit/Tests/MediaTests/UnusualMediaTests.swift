@preconcurrency import AVFoundation
import Core
import Testing
@testable import Media

private let context = FileJobContext()

/// Writes frames at times that the caller gives. The brightness of frame `n` is `Fixture.brightness(n)`.
private func writeFilm(_ url: URL, times: [Double], end: Double, keyframeEvery: Int = 1_000, codec: AVVideoCodecType = .h264,
                       start: Double = 0, size: CGSize = .init(width: 320, height: 240)) async throws {
    let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
    let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
        AVVideoCodecKey: codec, AVVideoWidthKey: size.width, AVVideoHeightKey: size.height,
        AVVideoCompressionPropertiesKey: [AVVideoMaxKeyFrameIntervalKey: keyframeEvery]])
    input.mediaTimeScale = 60_000
    let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input)
    writer.add(input)
    guard writer.startWriting() else { throw writer.error! }
    writer.startSession(atSourceTime: CMTime(seconds: start, preferredTimescale: 60_000))
    for (index, time) in times.enumerated() {
        while !input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(2)) }
        guard adaptor.append(Fixture.pixelBuffer(size, brightness: Fixture.brightness(index)), withPresentationTime: CMTime(seconds: time, preferredTimescale: 60_000)) else { throw writer.error! }
    }
    input.markAsFinished()
    writer.endSession(atSourceTime: CMTime(seconds: end, preferredTimescale: 60_000))
    await writer.finishWriting()
    if writer.status != .completed { throw writer.error! }
}
/// The same as a screen recording: still for 10 s, then 2 s of movement at 60 fps, then still for 10 s.
private var screenTimes: [Double] { (0..<10).map(Double.init) + (0..<120).map { 10 + Double($0) / 60 } + (12..<22).map(Double.init) }

private func outcome(_ work: () async throws -> URL) async -> String {
    do { let url = try await work(); return "OK \(url.lastPathComponent) \((try? await duration(url)) ?? -1)" } catch { return "ERROR \(error.localizedDescription)" }
}

@Suite(.serialized) struct UnusualMediaTests {
    @Test func exactTrimOfAScreenRecordingKeepsItsFrames() async throws {
        try await withFolder { (folder: URL) async throws in
            let source = folder.appending(path: "Screen.mov")
            try await writeFilm(source, times: screenTimes, end: 22)
            let facts = try await MediaFacts.load(source)
            let before = try await pictures(source).count { $0.time >= 9.5 && $0.time < 12.5 }
            let made = try await Trimmer.trim(source, start: 9.5, end: 12.5, exact: true, context: context)
            let shown = try await pictures(made)
            say("VFR exact trim: nominal \(facts.frameRate) fps, \(before) frames in this part, \(shown.count) after, result \(try await MediaFacts.load(made).frameRate) fps, duration \(try await duration(made))")
            #expect(shown.count >= before)
        }
    }
    @Test(arguments: [VideoCodec.h264, .hevc]) func conversionKeepsVariableFrames(_ codec: VideoCodec) async throws {
        try await withFolder { (folder: URL) async throws in
            let source = folder.appending(path: "Screen.mov")
            try await writeFilm(source, times: screenTimes, end: 22)
            let made = try await VideoConverter.convert(source, .init(codec: codec), context: context)
            let (old, new) = (try await pictures(source), try await pictures(made))
            say("VFR convert: \(old.count) -> \(new.count), biggest shift \(zip(old, new).map { abs($0.time - $1.time) }.max() ?? -1)")
            #expect(old.count == new.count)
        }
    }
    /// A screen recording has an average rate of one frame each second, but its frames can be 16 ms apart.
    @Test func exactTrimWithALowAverageRate() async throws {
        try await withFolder { (folder: URL) async throws in
            let source = folder.appending(path: "Slow.mov")
            // 30 still seconds, then 0.5 s of movement at 60 fps.
            try await writeFilm(source, times: (0..<30).map(Double.init) + (0..<30).map { 30 + Double($0) / 60 }, end: 30.5, keyframeEvery: 30)
            let asset = try await MediaAsset.open(source), facts = try await MediaFacts.load(asset)
            for start in [30.1, 30.2, 30.24] {
                let plan = try await Trimmer.plan(asset, facts, start: start, end: 30.5, exact: true)
                let made = try await Trimmer.trim(source, start: start, end: 30.5, exact: true, context: context)
                let shown = try await pictures(made)
                #expect(plan.method == .encodeVideo && !plan.isMoved)
                let expected = 30 + Int(((start - 30) * 60).rounded())
                #expect(abs((shown.first?.frame ?? -99) - Double(expected % 60)) <= 1, "\(start): \(shown.first.map { "\($0)" } ?? "no frame")")
            }
        }
    }
    @Test(arguments: [false, true]) func trimEdges(exact: Bool) async throws {
        try await withFolder { (folder: URL) async throws in
            let source = folder.appending(path: "Clip.mov")
            try await Fixture(seconds: 4, keyframeEvery: 60).write(to: source)
            for (start, end) in [(0, 4), (0, 0.001), (0, 0.01), (2, 2.01), (1.5, 1.501), (1.5, 1.53), (3.99, 4), (3.999, 4), (3.9999, 4), (0.0001, 4), (0, 99), (2.001, 3)] as [(Double, Double)] {
                let asset = try await MediaAsset.open(source), facts = try await MediaFacts.load(asset)
                let plan = try? await Trimmer.plan(asset, facts, start: start, end: end, exact: exact)
                let result = await outcome { try await Trimmer.trim(source, start: start, end: end, exact: exact, context: context) }
                let last = try names(in: folder).filter { $0 != "Clip.mov" }
                var frames = "-"
                for name in last {
                    let url = folder.appending(path: name)
                    let shown = try? await pictures(url)
                    frames = "\(shown?.count ?? -1) frames first \(shown?.first?.frame ?? -1) sound \((try? await sound(url, channels: 1, rate: 44_100).count) ?? -1)"
                    try FileManager.default.removeItem(at: url)
                }
                #expect(result.hasPrefix("OK") ? last.count == 1 : last.isEmpty, "\(start)-\(end): \(result), \(last)")
                if min(end, 4) - start >= 0.01 { #expect(result.hasPrefix("OK") && !frames.hasPrefix("0 ") && !frames.hasPrefix("-1 "), "\(start)-\(end): \(result) \(frames)") }
                if exact, let plan { #expect(abs(plan.start - start) < 0.006, "\(start)") }
            }
        }
    }
    @Test func trimSoundEdges() async throws {
        try await withFolder { (folder: URL) async throws in
            let m4a = folder.appending(path: "S.m4a"), wav = folder.appending(path: "S.wav")
            try await Fixture(seconds: 4, video: nil, fileType: .m4a).write(to: m4a)
            try await Fixture(seconds: 4, video: nil, fileType: .wav, audioFormat: kAudioFormatLinearPCM).write(to: wav)
            let mp3 = try await MP3Converter.convert(m4a, kilobits: 128, context: context)
            let flac = folder.appending(path: "S.flac")
            try copyToFLAC(wav, flac, bits: 16)
            for source in [m4a, wav, mp3, flac] {
                for (start, end) in [(0, 0.00001), (0, 0.001), (3.99999, 4), (0, 4), (1, 1.01)] as [(Double, Double)] {
                    let result = await outcome { try await Trimmer.trim(source, start: start, end: end, exact: false, context: context) }
                    if start == 0, end == 4 { #expect(result.hasPrefix("OK") && result.hasSuffix("-1") == false, "\(source.pathExtension): \(result)") }
                }
            }
        }
    }
    @Test(arguments: [(16, 44_100.0, 2), (24, 96_000, 2), (24, 48_000, 1), (24, 48_000, 6)]) func flacStaysLossless(bits: Int, rate: Double, channels: Int) async throws {
        try await withFolder { (folder: URL) async throws in
            let wav = folder.appending(path: "S.wav"), flac = folder.appending(path: "S.flac")
            try writePCM(wav, bits: bits, rate: rate, channels: channels, seconds: 3)
            try copyToFLAC(wav, flac, bits: bits)
            let made = try await Trimmer.trim(flac, start: 1, end: 2, exact: false, context: context)
            let (a, b) = (try ints(flac), try ints(made))
            let first = Int(rate) * channels
            say("flac \(bits) bit \(rate) \(channels) ch: \(b.count / channels) frames, the same \(Array(a[first..<first + b.count]) == b)")
            #expect(Array(a[first..<min(first + b.count, a.count)]) == b && b.count == Int(rate) * channels)
        }
    }

    @Test func strangeFiles() async throws {
        try await withFolder { (folder: URL) async throws in
            let good = folder.appending(path: "Good.mov"), m4a = folder.appending(path: "Sound.m4a"), wav = folder.appending(path: "Sound.wav")
            try await Fixture(seconds: 3).write(to: good)
            try await Fixture(seconds: 3, video: nil, fileType: .m4a).write(to: m4a)
            try await Fixture(seconds: 3, video: nil, fileType: .wav, audioFormat: kAudioFormatLinearPCM).write(to: wav)
            let mp3 = try await MP3Converter.convert(m4a, kilobits: 128, context: context)
            let data = try Data(contentsOf: good)
            let files = folder.appending(path: "in")
            try FileManager.default.createDirectory(at: files, withIntermediateDirectories: true)
            func put(_ name: String, _ data: Data) throws -> URL { let url = files.appending(path: name); try data.write(to: url); return url }
            var sources = [
                try put("empty.mov", Data()), try put("empty.mp3", Data()), try put("empty.flac", Data()), try put("empty.wav", Data()),
                try put("onebyte.mp4", Data([0])), try put("half.mov", data.prefix(data.count / 2)), try put("notail.mov", data.dropLast(40)),
                try put("video.mp3", data), try put("video.wav", data), try put("video.flac", data),
                try put("m4a.mp3", Data(contentsOf: m4a)), try put("m4a.wav", Data(contentsOf: m4a)), try put("m4a.flac", Data(contentsOf: m4a)),
                try put("wav.mp3", Data(contentsOf: wav)), try put("wav.flac", Data(contentsOf: wav)), try put("wav.m4a", Data(contentsOf: wav)),
                try put("mp3.wav", Data(contentsOf: mp3)), try put("mp3.m4a", Data(contentsOf: mp3)), try put("mp3.mp4", Data(contentsOf: mp3)),
                try put("halfwav.wav", Data(contentsOf: wav).prefix(100_000)), try put("half.mp3", Data(contentsOf: mp3).prefix(20_000)), try put("half.m4a", Data(contentsOf: m4a).prefix(20_000)),
            ]
            var corrupt = data
            for index in stride(from: 5_000, to: corrupt.count - 5_000, by: 97) { corrupt[index] = corrupt[index] &+ 77 }
            sources.append(try put("corrupt.mov", corrupt))
            sources.append(files.appending(path: "folder.mov"))
            try FileManager.default.createDirectory(at: sources.last!, withIntermediateDirectories: true)
            let originals = try names(in: files)
            for source in sources {
                let clock = ContinuousClock.now
                let video = await outcome { try await VideoConverter.convert(source, .init(codec: .hevc), context: context) }
                let sound = await outcome { try await MP3Converter.convert(source, kilobits: 128, context: context) }
                let trim = await outcome { try await Trimmer.trim(source, start: 0.5, end: 2, exact: true, context: context) }
                let made = try names(in: files).filter { !originals.contains($0) }
                let successes = [video, sound, trim].filter { $0.hasPrefix("OK") }
                #expect(made.count == successes.count, "\(source.lastPathComponent): \(made)")
                #expect(!successes.contains { $0.hasSuffix(" -1") }, "\(source.lastPathComponent): a new file does not play, \(successes)")
                if source.lastPathComponent.hasPrefix("empty") || source.lastPathComponent.hasPrefix("onebyte") { #expect(successes.isEmpty) }
                #expect(ContinuousClock.now - clock < .seconds(60), "\(source.lastPathComponent)")
                for name in try names(in: files) where !originals.contains(name) { try FileManager.default.removeItem(at: files.appending(path: name)) }
            }
        }
    }

    @Test(arguments: [(3, 48_000.0), (4, 48_000), (5, 44_100), (7, 48_000), (8, 96_000), (1, 192_000), (2, 384_000), (1, 4_000), (1, 12_345), (2, 37_800), (16, 48_000)])
    func mp3FromStrangeSound(channels: Int, rate: Double) async throws {
        try await withFolder { (folder: URL) async throws in
            let wav = folder.appending(path: "S.wav")
            try writePCM(wav, bits: 16, rate: rate, channels: channels, seconds: 2)
            let result = await outcome { try await MP3Converter.convert(wav, kilobits: 320, context: context) }
            let mp3 = folder.appending(path: "S.mp3")
            let level = (try? await sound(mp3, channels: 1, rate: 44_100)).map { loudness($0) } ?? -1
            say("mp3 from \(channels) ch \(rate): \(result) loudness \(level)")
            #expect(level > 0.05)
        }
    }

    @Test func soundWithAHole() async throws {
        try await withFolder { (folder: URL) async throws in
            // Two pieces of sound with 2 s of nothing between them, in an edited film.
            let source = folder.appending(path: "A.mov"), edited = folder.appending(path: "Edited.mov")
            try await Fixture(seconds: 3).write(to: source)
            let asset = AVURLAsset(url: source), film = AVMutableComposition()
            let audio = film.addMutableTrack(withMediaType: .audio, preferredTrackID: 1)!, track = try await asset.loadTracks(withMediaType: .audio)[0]
            try audio.insertTimeRange(CMTimeRange(start: .zero, duration: Trimmer.time(1)), of: track, at: .zero)
            audio.insertEmptyTimeRange(CMTimeRange(start: Trimmer.time(1), duration: Trimmer.time(2)))
            try audio.insertTimeRange(CMTimeRange(start: .zero, duration: Trimmer.time(1)), of: track, at: Trimmer.time(3))
            let session = AVAssetExportSession(asset: film, presetName: AVAssetExportPresetPassthrough)!
            try await session.export(to: edited, as: .mov)
            let made = try await MP3Converter.convert(edited, kilobits: 192, context: context)
            let all = try await sound(made, channels: 1, rate: 44_100)
            say("hole: \(try await duration(edited)) -> \(try await duration(made)), \(loudness(all[10_000..<40_000])) \(loudness(all[60_000..<120_000])) \(loudness(all[140_000..<170_000]))")
            #expect(abs(Double(all.count) / 44_100 - 4) < 0.05)
            let trimmed = try await Trimmer.trim(edited, start: 0.5, end: 3.5, exact: true, context: context)
            let length = try await duration(trimmed)
            #expect(abs(length - 3) < 0.1)
        }
    }

    @Test func longNames() async throws {
        try await withFolder { (folder: URL) async throws in
            for (length, letter) in [(251, "a"), (245, "a"), (125, "é"), (83, "東"), (62, "🎵")] {
                let source = folder.appending(path: String(repeating: letter, count: length) + ".mov")
                try await Fixture(seconds: 0.5).write(to: source)
                let bytes = source.lastPathComponent.utf8.count
                let video = await outcome { try await VideoConverter.convert(source, .init(container: .mov), context: context) }
                let sound = await outcome { try await MP3Converter.convert(source, kilobits: 128, context: context) }
                let again = await outcome { try await MP3Converter.convert(source, kilobits: 128, context: context) }
                let trim = await outcome { try await Trimmer.trim(source, start: 0, end: 0.3, exact: false, context: context) }
                for result in [video, sound, again, trim] { #expect(result.hasPrefix("OK"), "\(bytes) bytes: \(result.suffix(90))") }
            }
        }
    }

    @Test func originalChangesDuringAJob() async throws {
        try await withFolder { (folder: URL) async throws in
            for change in ["delete", "replace", "truncate", "delete folder"] {
                let inner = folder.appending(path: change)
                try FileManager.default.createDirectory(at: inner, withIntermediateDirectories: true)
                let source = inner.appending(path: "Film.mov")
                try await Fixture(size: .init(width: 1280, height: 720), seconds: 15).write(to: source)
                for kind in 0..<2 {
                    if !FileManager.default.fileExists(atPath: source.path) {
                        try FileManager.default.createDirectory(at: inner, withIntermediateDirectories: true)
                        try await Fixture(size: .init(width: 1280, height: 720), seconds: 15).write(to: source)
                    }
                    let job = Task { await outcome {
                        kind == 0 ? try await VideoConverter.convert(source, .init(codec: .hevc), context: context) : try await MP3Converter.convert(source, kilobits: 320, context: context)
                    } }
                    try await Task.sleep(for: .milliseconds(kind == 0 ? 150 : 25))
                    switch change {
                    case "delete": try FileManager.default.removeItem(at: source)
                    case "replace": try Data(repeating: 1, count: 100_000).write(to: source, options: .atomic)
                    case "truncate": let handle = try FileHandle(forWritingTo: source); try handle.truncate(atOffset: 200_000); try handle.close()
                    default: try FileManager.default.removeItem(at: inner)
                    }
                    let result = await job.value
                    let made = ((try? names(in: inner)) ?? []).filter { $0 != "Film.mov" }
                    #expect(result.hasPrefix("ERROR") ? made.isEmpty : !result.hasSuffix(" -1"), "\(change) kind \(kind): \(result), \(made)")
                    for name in made { try? FileManager.default.removeItem(at: inner.appending(path: name)) }
                    try? FileManager.default.removeItem(at: source)
                }
            }
        }
    }

    @Test @MainActor func cancelAtRandomMoments() async throws {
        try await withFolder { (folder: URL) async throws in
            let source = folder.appending(path: "Film.mov")
            try await Fixture(size: .init(width: 1280, height: 720), seconds: 4).write(to: source)
            let temporary = FileManager.default.temporaryDirectory
            let before = try names(in: temporary).count
            let works: [@Sendable (FileJobContext) async throws -> URL] = [
                { try await VideoConverter.convert(source, .init(codec: .hevc), context: $0) },
                { try await VideoConverter.convert(source, .init(container: .mov), context: $0) },
                { try await MP3Converter.convert(source, kilobits: 320, context: $0) },
                { try await Trimmer.trim(source, start: 0.7, end: 3, exact: true, context: $0) },
                { try await Trimmer.trim(source, start: 0.7, end: 3, exact: false, context: $0) },
            ]
            var states: [String: Int] = [:], slowest = Duration.zero
            let job = FileJob()
            for round in 0..<150 {
                let work = works[round % works.count]
                job.run { [try await work($0)] }
                try await Task.sleep(for: .microseconds(Int.random(in: 0...400_000)))
                let clock = ContinuousClock.now
                job.cancel()
                while job.isRunning { try await Task.sleep(for: .milliseconds(2)) }
                slowest = max(slowest, ContinuousClock.now - clock)
                let made = try names(in: folder).filter { $0 != "Film.mov" }
                switch job.state {
                case .finished(let urls): #expect(made == urls.map(\.lastPathComponent)); states["finished", default: 0] += 1
                case .cancelled: #expect(made.isEmpty, "\(made)"); states["cancelled", default: 0] += 1
                default: states["\(job.state)", default: 0] += 1; #expect(made.isEmpty)
                }
                for name in made { try FileManager.default.removeItem(at: folder.appending(path: name)) }
            }
            try await Task.sleep(for: .seconds(1))
            say("150 random cancels: \(states), slowest end \(slowest), temporary items \(before) -> \(try names(in: temporary).count)")
        }
    }

    @Test func rotationAndSpecialTransforms() async throws {
        try await withFolder { (folder: URL) async throws in
            for (index, transform) in [CGAffineTransform(rotationAngle: .pi), CGAffineTransform(rotationAngle: -.pi / 2), CGAffineTransform(scaleX: -1, y: 1), CGAffineTransform(rotationAngle: .pi / 2)].enumerated() {
                let source = folder.appending(path: "R\(index).mov")
                try await Fixture(seconds: 2, transform: transform, keyframeEvery: 60).write(to: source)
                let made = try await Trimmer.trim(source, start: 0.7, end: 1.5, exact: true, context: context)
                let fast = try await Trimmer.trim(source, start: 0.7, end: 1.5, exact: false, context: context)
                let size = try await MediaFacts.load(source).size
                let sizes = [try await MediaFacts.load(made).size, try await MediaFacts.load(fast).size]
                #expect(sizes == [size, size], "transform \(index)")
                let count = try await pictures(made).count
                #expect(count >= 22)
            }
        }
    }
}

func writePCM(_ url: URL, bits: Int, rate: Double, channels: Int, seconds: Double) throws {
    var bytes = Data()
    func put<T: FixedWidthInteger>(_ value: T) { withUnsafeBytes(of: value.littleEndian) { bytes.append(contentsOf: $0) } }
    let frames = Int(rate * seconds), size = frames * channels * bits / 8
    bytes.append(Data("RIFF".utf8)); put(UInt32(36 + size)); bytes.append(Data("WAVEfmt ".utf8)); put(UInt32(16)); put(UInt16(1))
    put(UInt16(channels)); put(UInt32(rate)); put(UInt32(Int(rate) * channels * bits / 8)); put(UInt16(channels * bits / 8)); put(UInt16(bits))
    bytes.append(Data("data".utf8)); put(UInt32(size))
    for frame in 0..<frames {
        let value = Int32(sin(Double(frame) / rate * 2 * .pi * 440) * 0.5 * Double(1 << (bits - 1))) | 1
        for _ in 0..<channels { withUnsafeBytes(of: value.littleEndian) { bytes.append(contentsOf: $0.prefix(bits / 8)) } }
    }
    try bytes.write(to: url)
}
private func copyToFLAC(_ wav: URL, _ flac: URL, bits: Int) throws {
    let input = try AVAudioFile(forReading: wav, commonFormat: .pcmFormatInt32, interleaved: true)
    var settings: [String: Any] = [AVFormatIDKey: kAudioFormatFLAC, AVSampleRateKey: input.fileFormat.sampleRate, AVNumberOfChannelsKey: input.fileFormat.channelCount,
                    AVEncoderBitDepthHintKey: bits]
    if let layout = input.fileFormat.settings[AVChannelLayoutKey] { settings[AVChannelLayoutKey] = layout }
    let output = try AVAudioFile(forWriting: flac, settings: settings, commonFormat: .pcmFormatInt32, interleaved: true)
    let buffer = AVAudioPCMBuffer(pcmFormat: input.processingFormat, frameCapacity: AVAudioFrameCount(input.length))!
    try input.read(into: buffer)
    try output.write(from: buffer)
}
private func ints(_ url: URL) throws -> [Int32] {
    let file = try AVAudioFile(forReading: url, commonFormat: .pcmFormatInt32, interleaved: true)
    let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length))!
    try file.read(into: buffer)
    return Array(UnsafeBufferPointer(start: buffer.int32ChannelData![0], count: Int(buffer.frameLength) * Int(file.processingFormat.channelCount)))
}
