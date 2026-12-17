@preconcurrency import AVFoundation
import Synchronization

/// Writes a recording while it runs. Approximately each second, the file on the disk becomes complete to that point.
/// Thus a crash, a power failure or a full disk loses only the last moments.
///
/// All work runs on `queue`. Thus all threads can use this safely.
final class RecordingFile: @unchecked Sendable {
    enum Ending: Sendable {
        case saved(URL)
        /// There was no recorded data yet. No file stays.
        case empty
        /// The write stopped by itself. The file contains the earlier data, if it is readable.
        case broken(URL, message: String)
    }

    static let fragment = CMTime(value: 1, timescale: 1)

    let url: URL
    private let queue = DispatchQueue(label: "io.github.aadyantmaity.notchery.recording")
    private let writer: AVAssetWriter
    private let video: AVAssetWriterInput?
    private let adaptor: AVAssetWriterInputPixelBufferAdaptor?
    private let audio: AVAssetWriterInput?
    private let toMono = MonoConverter()
    private let onFailure: @Sendable () -> Void
    private let currentLevel = Mutex<Float>(0)

    private var start: CMTime?
    private var lastFrame: CVPixelBuffer?
    private var lastVideoTime = CMTime.invalid
    private var audioEnd = CMTime.invalid
    /// The clock of the source at the start. The first sample cannot be much older.
    private let startedAt: CMTime?
    private var videoClock = TrackClock()
    private var audioClock = TrackClock()
    private var hasReportedFailure = false
    private var isClosed = false
    private var ending: Ending?
    private let finished = DispatchGroup()

    /// Refuses to replace a file. It calls `onFailure` one time if the write stops by itself.
    init(url: URL, format: CaptureFormat, kind: RecordingKind, startedAt: CMTime? = nil, onFailure: @escaping @Sendable () -> Void) throws {
        self.url = url
        self.startedAt = startedAt
        self.onFailure = onFailure
        guard !FileManager.default.fileExists(atPath: url.path) else { throw CocoaError(.fileWriteFileExists) }
        writer = try AVAssetWriter(outputURL: url, fileType: kind == .voice ? .m4a : .mov)
        writer.movieFragmentInterval = Self.fragment
        if let size = format.videoSize {
            let input = AVAssetWriterInput(mediaType: .video, outputSettings: Self.videoSettings(size))
            input.expectsMediaDataInRealTime = true
            adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input)
            video = input
            writer.add(input)
        } else {
            video = nil
            adaptor = nil
        }
        if format.hasAudio {
            let input = AVAssetWriterInput(mediaType: .audio, outputSettings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: MonoConverter.sampleRate, AVNumberOfChannelsKey: 1,
                AVEncoderBitRateKey: 128_000,
            ])
            input.expectsMediaDataInRealTime = true
            audio = input
            writer.add(input)
        } else {
            audio = nil
        }
        guard writer.startWriting() else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
        finished.enter()
    }

    /// H.264 plays on all devices, but its maximum is 4096 pixels. Larger displays need HEVC.
    static func videoSettings(_ size: CGSize) -> [String: Any] {
        let codec: AVVideoCodecType = size.width <= 4096 && size.height <= 2304 ? .h264 : .hevc
        // This is sufficient for sharp text. Screens usually do not move, thus the files are much smaller than this
        // value shows.
        let bitrate = min(max(size.width * size.height * 4, 4_000_000), 60_000_000)
        return [
            AVVideoCodecKey: codec, AVVideoWidthKey: Int(size.width), AVVideoHeightKey: Int(size.height),
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: Int(bitrate), AVVideoExpectedSourceFrameRateKey: 60,
                // A keyframe is a position where you can cut a recording without a new encode.
                AVVideoMaxKeyFrameIntervalDurationKey: 2,
            ],
            AVVideoColorPropertiesKey: [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2, AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
            ],
        ]
    }

    /// A value from 0 to 1, for a level meter.
    var level: Float { currentLevel.withLock { $0 } }

    func append(_ sample: CMSampleBuffer, _ track: CaptureTrack) {
        queue.sync {
            guard !isClosed, sample.isValid else { return }
            if start == nil, let startedAt, (startedAt - sample.presentationTimeStamp).seconds > 5 { return }
            switch track {
            case .video:
                guard let frame = sample.imageBuffer else { return }
                guard let time = videoClock.corrected(sample.presentationTimeStamp, after: lastVideoTime) else { return }
                appendFrame(frame, at: time)
            case .audio: appendSound(sample)
            }
            checkForFailure()
        }
    }

    /// A screen without movement sends no data. This writes the last picture again, thus the file on the disk stays
    /// current. It also prevents a queue of sound that waits for video.
    /// This does not wait, because the main thread calls it and the disk can be slow.
    func keepAlive(at time: CMTime) {
        queue.async { [self] in
            guard !isClosed, time.isNumeric else { return }
            let time = time + videoClock.offset
            if let lastFrame, (time - lastVideoTime).seconds >= 0.9 { appendFrame(lastFrame, at: time) }
            checkForFailure()
        }
    }

    /// Ends the file at `time`. Two calls are safe and get the same answer.
    func finish(at time: CMTime, completion: @escaping @Sendable (Ending) -> Void) {
        queue.async { [self] in
            finished.notify(queue: queue) { [self] in completion(ending ?? .empty) }
            guard !isClosed else { return }
            isClosed = true
            lastFrame = nil
            guard writer.status == .writing else { return end(brokenEnding) }
            guard start != nil else {
                // Also deletes the file, because it is empty.
                writer.cancelWriting()
                return end(.empty)
            }
            // The last picture stays on the screen until the end.
            let last = [time + (video == nil ? audioClock : videoClock).offset, lastVideoTime, audioEnd].filter(\.isNumeric).max() ?? time
            writer.endSession(atSourceTime: last)
            video?.markAsFinished()
            audio?.markAsFinished()
            writer.finishWriting { [self] in
                queue.async { [self] in end(writer.status == .completed ? .saved(url) : brokenEnding) }
            }
        }
    }

    /// Waits for `finish`. Use it when the app quits and no code can run after it.
    func waitUntilFinished(timeout: TimeInterval) { _ = finished.wait(timeout: .now() + timeout) }

    // MARK: On the queue

    private func end(_ ending: Ending) {
        self.ending = ending
        finished.leave()
    }

    private var brokenEnding: Ending {
        let error = writer.error.map { $0 as NSError }
        let chain = error.map { Array(sequence(first: $0) { $0.userInfo[NSUnderlyingErrorKey] as? NSError }) } ?? []
        let isFull = chain.contains(where: MediaAsset.isDiskFull)
        return .broken(url, message: isFull ? "The disk is full." : "The file could not be written any further.")
    }

    private func checkForFailure() {
        guard writer.status == .failed, !hasReportedFailure else { return }
        hasReportedFailure = true
        onFailure()
    }

    private func begin(at time: CMTime) {
        start = time
        writer.startSession(atSourceTime: time)
    }

    private func appendFrame(_ frame: CVPixelBuffer, at time: CMTime) {
        guard let video, let adaptor, writer.status == .writing else { return }
        if start == nil { begin(at: time) }
        // Each time must be later than the previous time. If not, the writer refuses the full file.
        guard video.isReadyForMoreMediaData, !lastVideoTime.isNumeric || time > lastVideoTime else { return }
        if adaptor.append(frame, withPresentationTime: time) {
            lastFrame = frame
            lastVideoTime = time
        }
    }

    private func appendSound(_ sample: CMSampleBuffer) {
        guard let audio, writer.status == .writing,
              let corrected = audioClock.corrected(sample.presentationTimeStamp, after: audioEnd) else { return }
        guard let mono = toMono.convert(sample, at: corrected) else { return }
        currentLevel.withLock { $0 = mono.peak }
        let time = mono.sample.presentationTimeStamp
        if start == nil {
            // With video, sound waits for the first picture.
            guard video == nil else { return }
            begin(at: time)
        }
        fillGap(until: time, in: audio)
        guard audio.isReadyForMoreMediaData, let start, time >= start, !audioEnd.isNumeric || time >= audioEnd else { return }
        if audio.append(mono.sample) { audioEnd = time + mono.sample.duration }
    }

    /// The writer removes a pause in the sound. Then all sound after the pause would be too early. Thus this writes
    /// silence. A smaller gap comes from a clock that is not exact, and silence there would be audible.
    private func fillGap(until time: CMTime, in audio: AVAssetWriterInput) {
        guard audioEnd.isNumeric, (time - audioEnd).seconds > 0.1 else { return }
        let limit = ContinuousClock.now + .seconds(3)
        while (time - audioEnd).seconds > 0.000_1 {
            // The encoder needs a short time for a long silence. The samples that follow wait in the queue of the device.
            guard audio.isReadyForMoreMediaData else {
                if writer.status != .writing || .now > limit { return }
                usleep(1_000)
                continue
            }
            let frames = min(Int(((time - audioEnd).seconds * MonoConverter.sampleRate).rounded()), Int(MonoConverter.sampleRate))
            guard frames > 0, let silence = MonoConverter.silence(frames: frames, at: audioEnd), audio.append(silence) else { return }
            audioEnd = audioEnd + CMTime(value: CMTimeValue(frames), timescale: CMTimeScale(MonoConverter.sampleRate))
        }
    }
}

/// Finds incorrect times. One incorrect time must not stop the recording.
private struct TrackClock {
    /// The difference after a jump of the clock.
    var offset = CMTime.zero
    /// The time of a sample after a large jump. The next sample shows if the clock changed or the time was incorrect.
    private var suspect = CMTime.invalid

    /// Nil if the app must ignore the sample.
    mutating func corrected(_ time: CMTime, after last: CMTime) -> CMTime? {
        guard time.isNumeric else { return nil }
        let new = time + offset
        guard last.isNumeric else { return new }
        let jump = (new - last).seconds
        if jump > -0.2, jump < 5 { suspect = .invalid; return new }
        guard suspect.isNumeric, abs((time - suspect).seconds) < 2 else { suspect = time; return nil }
        suspect = .invalid
        // A clock that goes back continues from the last sample. A long pause stays a pause.
        guard jump < 0 else { return new }
        offset = offset + (last - new)
        return last
    }
}

/// Changes the sound of all microphones to 48 kHz mono. Microphones have from 1 to many channels.
/// The format also changes when the user connects headphones during a recording. The file writer cannot accept such
/// a change.
final class MonoConverter {
    static let sampleRate = 48_000.0
    private static let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: sampleRate, channels: 1, interleaved: false)!
    private var converter: AVAudioConverter?
    private var mixer: AVAudioPCMBuffer?

    /// The end of the last part, on the clock of the samples.
    private var end = CMTime.invalid

    /// If the time between two parts is less than this number of seconds, there is no gap. The times of the parts
    /// are never exact.
    private static let tolerance = 0.05

    static func silence(frames: Int, at time: CMTime) -> CMSampleBuffer? {
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)) else { return nil }
        buffer.frameLength = AVAudioFrameCount(frames)
        buffer.floatChannelData![0].update(repeating: 0, count: frames)
        return sampleBuffer(buffer, at: time)
    }

    func convert(_ sample: CMSampleBuffer, at sampleTime: CMTime) -> (sample: CMSampleBuffer, peak: Float)? {
        guard let description = sample.formatDescription, let input = pcm(sample, description), input.frameLength > 0,
              let mono = mixed(input) else { return nil }
        let output: AVAudioPCMBuffer
        if mono.format.sampleRate == Self.sampleRate {
            output = mono
        } else {
            guard let resampled = resample(mono) else { return nil }
            output = resampled
        }
        var time = sampleTime
        if end.isNumeric, abs((time - end).seconds) < Self.tolerance { time = end }
        guard output.frameLength > 0, let made = Self.sampleBuffer(output, at: time) else { return nil }
        end = time + CMTime(value: CMTimeValue(output.frameLength), timescale: CMTimeScale(Self.sampleRate))
        let values = UnsafeBufferPointer(start: output.floatChannelData![0], count: Int(output.frameLength))
        return (made, min(values.reduce(0) { max($0, abs($1)) }, 1))
    }

    private func pcm(_ sample: CMSampleBuffer, _ description: CMFormatDescription) -> AVAudioPCMBuffer? {
        guard var basic = description.audioStreamBasicDescription else { return nil }
        let format: AVAudioFormat?
        if basic.mChannelsPerFrame > 2 {
            // Without a layout, AVAudioFormat refuses more than two channels.
            let layout = AVAudioChannelLayout(layoutTag: kAudioChannelLayoutTag_DiscreteInOrder | basic.mChannelsPerFrame)
            format = AVAudioFormat(streamDescription: &basic, channelLayout: layout)
        } else {
            format = AVAudioFormat(streamDescription: &basic)
        }
        guard let format, let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(sample.numSamples)) else { return nil }
        buffer.frameLength = AVAudioFrameCount(sample.numSamples)
        let status = CMSampleBufferCopyPCMDataIntoAudioBufferList(
            sample, at: 0, frameCount: Int32(sample.numSamples), into: buffer.mutableAudioBufferList)
        return status == noErr ? buffer : nil
    }

    /// Adds all channels together, then divides by the square root. Thus a microphone on one of many channels stays
    /// loud enough. The same voice on two channels does not become too loud.
    private func mixed(_ input: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        guard let floats = asFloat(input) else { return nil }
        let channels = Int(floats.format.channelCount)
        if channels == 1 { return floats }
        guard let data = floats.floatChannelData,
              let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: input.format.sampleRate, channels: 1, interleaved: false),
              let output = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: input.frameLength) else { return nil }
        output.frameLength = input.frameLength
        let target = output.floatChannelData![0]
        let gain = 1 / Float(channels).squareRoot()
        for frame in 0..<Int(input.frameLength) {
            var sum: Float = 0
            for channel in 0..<channels { sum += data[channel][frame] }
            target[frame] = min(max(sum * gain, -1), 1)
        }
        return output
    }

    private func asFloat(_ input: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        if input.format.commonFormat == .pcmFormatFloat32, !input.format.isInterleaved { return input }
        let format = input.format.channelLayout.map {
            AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: input.format.sampleRate, interleaved: false, channelLayout: $0)
        } ?? AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: input.format.sampleRate, channels: input.format.channelCount, interleaved: false)
        guard let format, let converter = AVAudioConverter(from: input.format, to: format),
              let output = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: input.frameLength) else { return nil }
        do { try converter.convert(to: output, from: input) } catch { return nil }
        return output
    }

    private func resample(_ input: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        // This stays between parts, because the resampler keeps the end of the last part.
        if converter?.inputFormat != input.format { converter = AVAudioConverter(from: input.format, to: Self.format) }
        let capacity = AVAudioFrameCount(Double(input.frameLength) * Self.sampleRate / input.format.sampleRate) + 64
        guard let converter, let output = AVAudioPCMBuffer(pcmFormat: Self.format, frameCapacity: capacity) else { return nil }
        nonisolated(unsafe) var next: AVAudioPCMBuffer? = input
        var error: NSError?
        let status = converter.convert(to: output, error: &error) { _, state in
            defer { next = nil }
            state.pointee = next == nil ? .noDataNow : .haveData
            return next
        }
        return status == .error ? nil : output
    }

    private static func sampleBuffer(_ buffer: AVAudioPCMBuffer, at time: CMTime) -> CMSampleBuffer? {
        var timing = CMSampleTimingInfo(
            duration: CMTime(value: 1, timescale: CMTimeScale(sampleRate)), presentationTimeStamp: time, decodeTimeStamp: .invalid)
        var made: CMSampleBuffer?
        guard CMSampleBufferCreate(
            allocator: nil, dataBuffer: nil, dataReady: false, makeDataReadyCallback: nil, refcon: nil,
            formatDescription: buffer.format.formatDescription, sampleCount: CMItemCount(buffer.frameLength), sampleTimingEntryCount: 1,
            sampleTimingArray: &timing, sampleSizeEntryCount: 0, sampleSizeArray: nil, sampleBufferOut: &made) == noErr, let made,
            CMSampleBufferSetDataBufferFromAudioBufferList(
                made, blockBufferAllocator: nil, blockBufferMemoryAllocator: nil, flags: 0, bufferList: buffer.audioBufferList) == noErr
        else { return nil }
        return made
    }
}
