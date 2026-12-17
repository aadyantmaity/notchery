@preconcurrency import AVFoundation
import Core
import UniformTypeIdentifiers

/// The type of a file, from its name only. Suggestions run each time the panel opens, thus they never read the disk.
enum MediaFiles {
    enum Kind: Sendable { case video, audio }

    /// Common formats that macOS cannot read. Some of them also have no known type.
    private static let unreadableVideo: Set<String> = ["mkv", "webm", "flv", "f4v", "wmv", "ogv", "rm", "rmvb", "vob", "divx"]
    private static let unreadableAudio: Set<String> = ["wma", "ape", "wv", "mid", "midi", "mka"]
    /// This is usually TypeScript and not video.
    private static let notMedia: Set<String> = ["ts", "mts", "cts"]
    private static let readable = AVURLAsset.audiovisualContentTypes

    static func kind(_ url: URL) -> (kind: Kind, isReadable: Bool)? {
        let ext = url.pathExtension.lowercased()
        guard url.isFileURL, !ext.isEmpty, !notMedia.contains(ext) else { return nil }
        if unreadableVideo.contains(ext) { return (.video, false) }
        if unreadableAudio.contains(ext) { return (.audio, false) }
        guard let type = UTType(filenameExtension: ext), type.conforms(to: .audiovisualContent),
              readable.contains(where: { type.conforms(to: $0) }) else { return nil }
        return (type.conforms(to: .movie) ? .video : .audio, true)
    }

    /// For drop areas and file dialogs. It includes files that macOS cannot read, thus the tool can tell the user.
    static let videoTypes: [UTType] = [.movie] + unreadableVideo.sorted().compactMap { UTType(filenameExtension: $0) }
    static let allTypes: [UTType] = videoTypes + [.audio] + unreadableAudio.sorted().compactMap { UTType(filenameExtension: $0) }

    // MARK: Suggestions

    /// The score when all files are media, or 0. The tool accepts files that macOS cannot read, but the app never
    /// suggests it for them.
    private static func score(_ input: ToolInput, video: Double, audio: Double) -> Double {
        guard !input.files.isEmpty else { return 0 }
        var lowest = 1.0
        for file in input.files {
            guard let found = kind(file) else { return 0 }
            let score = found.kind == .video ? video : audio
            lowest = min(lowest, found.isReadable ? score : min(score, 0.3))
        }
        return lowest
    }

    static func converterScore(_ input: ToolInput) -> Double { score(input, video: 0.95, audio: 0) }

    static func mp3Score(_ input: ToolInput) -> Double {
        let isMP3 = input.files.contains { $0.pathExtension.lowercased() == "mp3" }
        return min(score(input, video: 0.9, audio: 0.9), isMP3 ? 0.3 : 1)
    }

    static func trimScore(_ input: ToolInput) -> Double { input.files.count == 1 ? score(input, video: 0.85, audio: 0.85) : 0 }
}

/// The important data of a file before and after a conversion.
struct MediaFacts: Sendable, Equatable {
    var duration = 0.0
    var videoCodec: FourCharCode?
    /// The visible size, after rotation.
    var size = CGSize.zero
    var frameRate = 0.0
    var isHDR = false
    var hasAlpha = false
    var audioCodecs: [FourCharCode] = []
    var subtitleTracks = 0

    var hasVideo: Bool { videoCodec != nil }
    var hasAudio: Bool { !audioCodecs.isEmpty }
    var isHEVC: Bool { videoCodec.map { Self.hevc.contains($0) } ?? false }
    var isH264: Bool { videoCodec.map { Self.h264.contains($0) } ?? false }
    var isProRes: Bool { videoCodec.map { Self.proRes.contains($0) } ?? false }

    private static let h264 = Set(["avc1", "avc3"].map(fourCC))
    private static let hevc = Set(["hvc1", "hev1", "dvh1", "dvhe", "muxa"].map(fourCC))
    private static let proRes = Set(["apco", "apcs", "apcn", "apch", "ap4h", "ap4x"].map(fourCC))
    /// Sound that plays in an MP4 on almost all devices. Sound without compression does not.
    private static let mp4Audio = Set(["aac ", "aach", "aacp", "ac-3", "ec-3", "alac", ".mp3"].map(fourCC))
    var audioFitsMP4: Bool { audioCodecs.allSatisfy(Self.mp4Audio.contains) }

    static func fourCC(_ text: String) -> FourCharCode { text.utf8.reduce(0) { $0 << 8 | FourCharCode($1) } }

    static func load(_ url: URL) async throws -> MediaFacts { try await load(MediaAsset.open(url)) }

    static func load(_ asset: AVURLAsset) async throws -> MediaFacts {
        var facts = MediaFacts(duration: try await asset.load(.duration).seconds)
        guard facts.duration.isFinite else { throw Problem("The length of this file is not known, so it cannot be used.") }
        for track in try await asset.load(.tracks) {
            switch track.mediaType {
            case .video where facts.videoCodec == nil:
                let (formats, size, transform, rate, characteristics) = try await track.load(
                    .formatDescriptions, .naturalSize, .preferredTransform, .nominalFrameRate, .mediaCharacteristics)
                facts.videoCodec = formats.first?.mediaSubType.rawValue
                let shown = CGRect(origin: .zero, size: size).applying(transform)
                facts.size = CGSize(width: shown.width.rounded(), height: shown.height.rounded())
                facts.frameRate = Double(rate)
                facts.isHDR = characteristics.contains(.containsHDRVideo)
                facts.hasAlpha = characteristics.contains(.containsAlphaChannel)
            case .audio:
                if let format = try await track.load(.formatDescriptions).first { facts.audioCodecs.append(format.mediaSubType.rawValue) }
            case .subtitle, .closedCaption: facts.subtitleTracks += 1
            default: break
            }
        }
        return facts
    }
}

enum MediaAsset {
    /// Opens a file, or tells in simple words why this is not possible.
    static func open(_ url: URL) async throws -> AVURLAsset {
        guard FileManager.default.fileExists(atPath: url.path) else { throw Problem("The file is no longer there.") }
        guard FileManager.default.isReadableFile(atPath: url.path) else { throw Problem("You do not have permission to read this file.") }
        // Without this, a trim of some files would have an error of some frames.
        let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        do {
            let (isProtected, tracks) = try await asset.load(.hasProtectedContent, .tracks)
            guard !isProtected else { throw Problem("This file is copy protected, so it cannot be converted.") }
            guard !tracks.isEmpty else { throw unreadable(url) }
            return asset
        } catch let problem as Problem {
            throw problem
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw unreadable(url)
        }
    }

    static func unreadable(_ url: URL) -> Problem {
        let ext = url.pathExtension.uppercased()
        if let found = MediaFiles.kind(url), !found.isReadable {
            return Problem("macOS cannot read \(ext) files. An app such as HandBrake or VLC can turn it into \(found.kind == .video ? "MP4" : "M4A") first.")
        }
        return Problem("macOS cannot read this file. It may be damaged, incomplete, or use a codec macOS does not have.")
    }

    /// Changes the usual errors into text that tells the user what to do.
    static func explain(_ error: any Error, _ url: URL) -> any Error {
        if error is Problem || error is CancellationError { return error }
        let error = error as NSError
        let chain = sequence(first: error) { $0.userInfo[NSUnderlyingErrorKey] as? NSError }
        if chain.contains(where: isDiskFull) { return Problem("The disk is full. Make some room and try again.") }
        if error.domain == AVFoundationErrorDomain, error.code == AVError.decoderNotFound.rawValue || error.code == AVError.fileFormatNotRecognized.rawValue {
            return unreadable(url)
        }
        return error
    }

    static func isDiskFull(_ error: NSError) -> Bool {
        error.domain == AVFoundationErrorDomain && error.code == AVError.diskFull.rawValue
            || error.domain == NSPOSIXErrorDomain && error.code == Int(ENOSPC)
            || error.domain == NSCocoaErrorDomain && error.code == CocoaError.fileWriteOutOfSpace.rawValue
            || error.domain == NSOSStatusErrorDomain && error.code == -34
    }
}
