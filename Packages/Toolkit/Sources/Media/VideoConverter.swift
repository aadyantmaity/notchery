@preconcurrency import AVFoundation
import Core

enum VideoContainer: String, CaseIterable, Sendable {
    case mp4, mov
    var title: String { rawValue.uppercased() }
    var fileType: AVFileType { self == .mp4 ? .mp4 : .mov }
}

enum VideoCodec: CaseIterable, Sendable {
    case h264, hevc
    var title: String { self == .h264 ? "H.264" : "HEVC" }
    /// The two codecs keep the size, the frame rate and all audio tracks. Only HEVC can contain HDR.
    var preset: String { self == .h264 ? AVAssetExportPresetHighestQuality : AVAssetExportPresetHEVCHighestQuality }
}

struct VideoSettings: Equatable, Sendable {
    var container = VideoContainer.mp4
    var codec = VideoCodec.h264
}

enum VideoConverter {
    /// If the picture already has the correct codec, the app copies it. This is quick and causes no loss.
    static func copiesVideo(_ facts: MediaFacts, _ settings: VideoSettings) -> Bool {
        settings.codec == .h264 ? facts.isH264 : facts.isHEVC
    }

    /// The data that the conversion will lose. The app knows this before the work starts.
    static func expectedLosses(_ facts: MediaFacts, _ settings: VideoSettings) -> [String] {
        guard !copiesVideo(facts, settings) else { return [] }
        var losses: [String] = []
        if facts.isHDR, settings.codec == .h264 { losses.append("H.264 cannot keep HDR. Choose HEVC to keep it.") }
        if facts.hasAlpha { losses.append("Transparency is lost.") }
        return losses
    }

    /// The data that the conversion lost. The app compares the new file with the original to find it.
    static func losses(from before: MediaFacts, to after: MediaFacts) -> [String] {
        var losses: [String] = []
        if before.isHDR, !after.isHDR { losses.append("HDR became standard color") }
        if before.hasAlpha, !after.hasAlpha { losses.append("transparency") }
        if after.size.width < before.size.width - 2 || after.size.height < before.size.height - 2 {
            losses.append("size went from \(text(before.size)) to \(text(after.size))")
        }
        if after.frameRate < before.frameRate * 0.97 {
            losses.append("frame rate went from \(text(before.frameRate)) to \(text(after.frameRate))")
        }
        let missingAudio = before.audioCodecs.count - after.audioCodecs.count
        if missingAudio > 0 { losses.append(missingAudio == 1 ? "1 audio track" : "\(missingAudio) audio tracks") }
        if after.subtitleTracks < before.subtitleTracks { losses.append("subtitles") }
        return losses
    }

    private static func text(_ size: CGSize) -> String { "\(Int(size.width))×\(Int(size.height))" }
    private static func text(_ rate: Double) -> String { rate.formatted(.number.precision(.fractionLength(0...2))) }

    static func convert(_ source: URL, _ settings: VideoSettings, context: FileJobContext) async throws -> URL {
        let asset = try await MediaAsset.open(source)
        let facts = try await MediaFacts.load(asset)
        guard facts.hasVideo else { throw Problem("This file has no video in it.") }
        let ext = settings.container.rawValue
        let isSameKind = source.pathExtension.lowercased() == ext
        return try await context.write(nextTo: source, suffix: isSameKind ? "converted" : "", extension: ext) { target in
            if copiesVideo(facts, settings), settings.container == .mov || facts.audioFitsMP4 {
                do {
                    try await Export.run(asset, preset: AVAssetExportPresetPassthrough, as: settings.container.fileType, to: target, context: context)
                    return
                } catch {
                    if error is CancellationError { throw error }
                    // The app cannot copy a part of this file. Thus it encodes the file below.
                    try? FileManager.default.removeItem(at: target)
                }
            }
            try await Export.run(asset, preset: settings.codec.preset, as: settings.container.fileType, to: target, context: context)
        }
    }
}
