@preconcurrency import AVFoundation
import Core

/// Runs an `AVAssetExportSession` with progress and cancel.
enum Export {
    static func run(
        _ asset: AVURLAsset, preset: String, as type: AVFileType, to url: URL, range: CMTimeRange? = nil,
        composition: AVVideoComposition? = nil, context: FileJobContext
    ) async throws {
        guard await AVAssetExportSession.compatibility(ofExportPreset: preset, with: asset, outputFileType: type),
              let made = AVAssetExportSession(asset: asset, presetName: preset) else {
            throw Problem("macOS cannot make this kind of file from \(asset.url.lastPathComponent).")
        }
        // It is correct to read `states` during an export, but the class is not marked Sendable.
        nonisolated(unsafe) let session = made
        if let range { session.timeRange = range }
        session.videoComposition = composition
        // Puts the index first. Thus players and browsers can start before they have the full file.
        session.shouldOptimizeForNetworkUse = true
        let progress = Task {
            for await state in session.states(updateInterval: 0.2) {
                if case .exporting(let progress) = state { context.report(progress.fractionCompleted) }
            }
        }
        defer { progress.cancel() }
        do {
            try await session.export(to: url, as: type)
        } catch {
            try Task.checkCancellation()
            throw MediaAsset.explain(error, asset.url)
        }
        try Task.checkCancellation()
    }
}
