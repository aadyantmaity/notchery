@preconcurrency import AVFoundation
import Core

enum MP3Converter {
    static let bitrates = [128, 192, 256, 320]

    static func convert(_ source: URL, kilobits: Int, context: FileJobContext) async throws -> URL {
        let asset = try await MediaAsset.open(source)
        let isMP3 = source.pathExtension.lowercased() == "mp3"
        return try await context.write(nextTo: source, suffix: isMP3 ? "converted" : "", extension: "mp3") { target in
            try await encode(asset, kilobits: kilobits, to: target, context: context)
        }
    }

    static func tags(of asset: AVURLAsset) async throws -> MediaTags {
        let items = try await asset.load(.commonMetadata)
        func value(_ id: AVMetadataIdentifier) async throws -> String? {
            try await AVMetadataItem.metadataItems(from: items, filteredByIdentifier: id).first?.load(.stringValue)
        }
        return MediaTags(
            title: try await value(.commonIdentifierTitle), artist: try await value(.commonIdentifierArtist),
            album: try await value(.commonIdentifierAlbumName))
    }

    /// Reads, encodes and writes a small part at a time. Thus the length of the film is not important.
    static func encode(
        _ asset: AVURLAsset, kilobits: Int, range: CMTimeRange? = nil, to target: URL, context: FileJobContext
    ) async throws {
        let tracks = try await asset.loadTracks(withMediaType: .audio)
        // A film can have more than one track, such as other languages. A player uses the enabled track.
        var chosen = tracks.first
        for track in tracks where try await track.load(.isEnabled) { chosen = track; break }
        guard let track = chosen else { throw Problem("There is no sound in this file, so there is nothing to make an MP3 from.") }
        let (formats, trackRange) = try await track.load(.formatDescriptions, .timeRange)
        guard let format = formats.first?.audioStreamBasicDescription, format.mSampleRate > 0 else { throw MediaAsset.unreadable(asset.url) }

        let rate = MP3Encoder.sampleRate(for: format.mSampleRate)
        let channels = format.mChannelsPerFrame == 1 ? 1 : 2
        let tags = try await tags(of: asset)
        let wanted = range ?? trackRange
        do {
            try await onOwnThread { checkCancelled in
                try write(track, of: asset, tags, kilobits: kilobits, rate: rate, channels: channels, range: wanted, to: target, context, checkCancelled)
            }
        } catch {
            throw MediaAsset.explain(error, asset.url)
        }
    }

    private static func write(
        _ track: AVAssetTrack, of asset: AVURLAsset, _ tags: MediaTags, kilobits: Int, rate: Int, channels: Int, range: CMTimeRange,
        to target: URL, _ context: FileJobContext, _ checkCancelled: () throws -> Void
    ) throws {
        let encoder = try MP3Encoder(sampleRate: rate, channels: channels, kilobits: kilobits, tags: tags)

        let reader = try AVAssetReader(asset: asset)
        reader.timeRange = range
        // Core Audio changes the sample rate. It also mixes surround sound to stereo, with the center channel on the
        // two sides.
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: rate, AVNumberOfChannelsKey: channels,
            AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true, AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false,
        ])
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { throw MediaAsset.unreadable(asset.url) }
        reader.add(output)
        guard reader.startReading() else { throw reader.error ?? MediaAsset.unreadable(asset.url) }
        defer { reader.cancelReading() }

        guard FileManager.default.createFile(atPath: target.path, contents: nil) else { throw CocoaError(.fileWriteUnknown) }
        let file = try FileHandle(forWritingTo: target)
        defer { try? file.close() }
        let tagData = encoder.tagData()
        try file.write(contentsOf: tagData)
        var samples: [Float] = []
        var frames = 0
        while let piece = output.copyNextSampleBuffer() {
            try checkCancelled()
            guard let block = piece.dataBuffer else { continue }
            // Adds silence where the film has no sound for some time. Thus the sound after it does not come too
            // early.
            let start = (piece.presentationTimeStamp - range.start).seconds * Double(rate)
            let gap = start.isFinite ? Int(start.rounded()) - frames : 0
            if gap > rate / 100 { frames += try writeSilence(gap, channels: channels, with: encoder, to: file, checkCancelled) }
            let count = block.dataLength / MemoryLayout<Float>.size
            if samples.count != count { samples = [Float](repeating: 0, count: count) }
            try samples.withUnsafeMutableBytes { try block.copyDataBytes(to: $0) }
            try file.write(contentsOf: samples.withUnsafeBufferPointer(encoder.encode))
            frames += count / channels
            context.report(Double(frames) / Double(rate) / max(range.duration.seconds, 0.001))
        }
        try checkCancelled()
        if reader.status == .failed { throw reader.error ?? MediaAsset.unreadable(asset.url) }
        guard frames > 0 else { throw Problem("The sound in this file is empty.") }
        try file.write(contentsOf: encoder.finish())
        try file.seek(toOffset: UInt64(tagData.count))
        try file.write(contentsOf: encoder.lengthFrame())
    }

    private static func writeSilence(_ frames: Int, channels: Int, with encoder: MP3Encoder, to file: FileHandle, _ checkCancelled: () throws -> Void) throws -> Int {
        var left = frames
        let silence = [Float](repeating: 0, count: 8_192 * channels)
        while left > 0 {
            try checkCancelled()
            let count = min(left, 8_192)
            try file.write(contentsOf: silence.withUnsafeBufferPointer { try encoder.encode(.init(rebasing: $0[..<(count * channels)])) })
            left -= count
        }
        return frames
    }
}
