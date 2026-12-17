@preconcurrency import AVFoundation
import Core

/// How the app can cut a file, and the precision of the cut.
enum TrimMethod: Equatable, Sendable {
    /// The app copies the data. Then video must start at a keyframe.
    case copy
    /// The app encodes the picture again. Thus it can start at any frame.
    case encodeVideo
    /// Lossless sound that macOS cuts only when it writes the sound again. This causes no loss.
    case rewriteFLAC
    /// macOS cannot write MP3. Thus LAME encodes it again.
    case encodeMP3
}

struct TrimPlan: Equatable, Sendable {
    var method: TrimMethod
    /// The real start of the result, in seconds. It is earlier than the selected time if it moved to a keyframe.
    var start: Double
    var end: Double
    var fileExtension: String
    var isMoved: Bool

    /// The information for the user before the cut, or nil if there is none.
    var note: String? {
        if isMoved { return "Starts at \(MediaTime.exact(start)), the last keyframe before yours. Exact keeps your start, but encodes again." }
        switch method {
        case .copy: return nil
        case .encodeVideo: return "The video is encoded again to start exactly there."
        case .rewriteFLAC: return "Exact, with nothing lost."
        case .encodeMP3: return "Exact. An MP3 has to be encoded again."
        }
    }
}

enum Trimmer {
    /// File types that do not change. All other types become MOV or M4A.
    private static let fileTypes: [String: AVFileType] = [
        "mp4": .mp4, "m4v": .m4v, "mov": .mov, "qt": .mov, "m4a": .m4a, "m4b": .m4a,
        "wav": .wav, "aif": .aiff, "aiff": .aiff, "caf": .caf,
    ]

    static func plan(_ asset: AVURLAsset, _ facts: MediaFacts, start: Double, end: Double, exact: Bool) async throws -> TrimPlan {
        let end = min(end, facts.duration)
        guard start >= 0, start < end else { throw Problem("The end has to be after the start.") }
        let ext = asset.url.pathExtension.lowercased()
        func plan(_ method: TrimMethod, from start: Double = start, as ext: String? = nil, moved: Bool = false) -> TrimPlan {
            TrimPlan(method: method, start: start, end: end, fileExtension: ext ?? asset.url.pathExtension, isMoved: moved)
        }
        guard facts.hasVideo else {
            switch ext {
            case "mp3": return plan(.encodeMP3)
            case "flac": return plan(.rewriteFLAC)
            default: return plan(.copy, as: fileTypes[ext] == nil ? "m4a" : nil)
            }
        }
        let container = fileTypes[ext] == nil ? "mov" : nil
        let keyframe = try await keyframe(atOrBefore: start, in: asset)
        // The user types times in milliseconds, but frames have fractions of them. The average frame rate is not useful
        // here, because a screen recording has long and short frames.
        // 8.3333 s becomes 8.333 in the field, thus the keyframe can also be a little later.
        if let keyframe, abs(start - keyframe) <= 0.005 { return plan(.copy, from: keyframe, as: container) }
        if let keyframe {
            return exact ? plan(.encodeVideo, as: facts.isProRes || facts.hasAlpha ? "mov" : container) : plan(.copy, from: keyframe, as: container, moved: true)
        }
        return plan(.copy, as: container)
    }

    /// The last position at or before `seconds` where the video can start without an encode. Nil if it is not known.
    static func keyframe(atOrBefore seconds: Double, in asset: AVURLAsset) async throws -> Double? {
        guard let track = try await asset.loadTracks(withMediaType: .video).first else { return nil }
        let (canStep, segments) = try await track.load(.canProvideSampleCursors, .segments)
        // Samples have their own times. In MP4, they are frequently one or two frames later than the time in a
        // player.
        guard canStep, let segment = segments.last(where: { !$0.isEmpty && $0.timeMapping.target.start.seconds <= seconds })?.timeMapping,
              segment.source.duration.seconds > 0 else { return nil }
        let speed = segment.target.duration.seconds / segment.source.duration.seconds
        let wanted = segment.source.start.seconds + (seconds - segment.target.start.seconds) / speed
        guard let cursor = track.makeSampleCursor(presentationTimeStamp: time(wanted + 0.001)) else { return nil }
        while !cursor.currentSampleSyncInfo.sampleIsFullSync.boolValue || cursor.presentationTimeStamp.seconds > wanted + 0.001 {
            guard cursor.stepInDecodeOrder(byCount: -1) == -1 else { return segment.target.start.seconds }
        }
        return segment.target.start.seconds + max(cursor.presentationTimeStamp.seconds - segment.source.start.seconds, 0) * speed
    }

    static func time(_ seconds: Double) -> CMTime { CMTime(seconds: seconds, preferredTimescale: 600_000) }

    static func trim(_ source: URL, start: Double, end: Double, exact: Bool, context: FileJobContext) async throws -> URL {
        let asset = try await MediaAsset.open(source)
        let facts = try await MediaFacts.load(asset)
        let plan = try await plan(asset, facts, start: start, end: end, exact: exact)
        let range = CMTimeRange(start: time(plan.start), end: time(plan.end))
        return try await context.write(nextTo: source, suffix: "trimmed", extension: plan.fileExtension) { target in
            switch plan.method {
            case .copy:
                try await Export.run(asset, preset: AVAssetExportPresetPassthrough, as: fileType(plan), to: target, range: range, context: context)
            case .encodeVideo:
                // Without a composition, the export copies the video when the codec is already correct.
                let composition = try await AVVideoComposition.videoComposition(withPropertiesOf: asset)
                try await Export.run(asset, preset: preset(facts), as: fileType(plan), to: target, range: range, composition: composition, context: context)
            case .rewriteFLAC:
                try await onOwnThread { try rewriteFLAC(source, start: plan.start, end: plan.end, to: target, context: context, $0) }
            case .encodeMP3:
                let rate = try await asset.loadTracks(withMediaType: .audio).first?.load(.estimatedDataRate) ?? 0
                try await MP3Converter.encode(asset, kilobits: mp3Bitrate(for: Double(rate) / 1000), range: range, to: target, context: context)
            }
        }
    }

    private static func fileType(_ plan: TrimPlan) -> AVFileType { fileTypes[plan.fileExtension.lowercased()] ?? .mov }

    /// Keeps the codec of the original if the app can write it.
    static func preset(_ facts: MediaFacts) -> String {
        if facts.isProRes { return facts.hasAlpha ? AVAssetExportPresetAppleProRes4444LPCM : AVAssetExportPresetAppleProRes422LPCM }
        if facts.hasAlpha { return AVAssetExportPresetHEVCHighestQualityWithAlpha }
        let isLarge = max(facts.size.width, facts.size.height) > 3840 || min(facts.size.width, facts.size.height) > 2160
        return facts.isHEVC || facts.isHDR || isLarge ? AVAssetExportPresetHEVCHighestQuality : AVAssetExportPresetHighestQuality
    }

    /// One step above the original, because a second encode causes some loss of quality.
    static func mp3Bitrate(for kilobits: Double) -> Int { MP3Converter.bitrates.first { Double($0) > kilobits + 8 } ?? 320 }

    /// Export sessions cannot write FLAC. Thus this code copies the sound.
    static func rewriteFLAC(_ source: URL, start: Double, end: Double, to target: URL, context: FileJobContext, _ checkCancelled: () throws -> Void) throws {
        let input = try AVAudioFile(forReading: source, commonFormat: .pcmFormatInt32, interleaved: true)
        let rate = input.processingFormat.sampleRate
        let first = AVAudioFramePosition((start * rate).rounded())
        let last = min(AVAudioFramePosition((end * rate).rounded()), input.length)
        guard first < last else { throw Problem("The end has to be after the start.") }
        // macOS writes no sound if there is less than one block.
        guard last - first >= 4_608 else { throw Problem("This part is too short for FLAC. Choose at least \((4_608 / rate).formatted(.number.precision(.fractionLength(2)).rounded(rule: .up))) seconds.") }
        let output = try AVAudioFile(forWriting: target, settings: input.fileFormat.settings, commonFormat: .pcmFormatInt32, interleaved: true)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: input.processingFormat, frameCapacity: 65_536) else { throw Problem("There is not enough memory.") }
        input.framePosition = first
        while input.framePosition < last {
            try checkCancelled()
            try input.read(into: buffer, frameCount: AVAudioFrameCount(min(last - input.framePosition, 65_536)))
            guard buffer.frameLength > 0 else { break }
            try output.write(from: buffer)
            context.report(Double(input.framePosition - first) / Double(last - first))
        }
    }
}
