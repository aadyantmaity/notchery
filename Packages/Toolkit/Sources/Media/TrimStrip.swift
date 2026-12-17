@preconcurrency import AVFoundation
import Core
import SwiftUI

/// Changes times to positions on the strip. The two handles are outside the part that they select.
struct TrimScale: Equatable {
    static let handle: CGFloat = 14
    enum Target: Equatable { case start, end, position }

    let width: CGFloat
    let duration: Double

    private var track: CGFloat { max(width - 2 * Self.handle, 1) }

    func x(_ time: Double) -> CGFloat { Self.handle + track * (duration > 0 ? min(max(time / duration, 0), 1) : 0) }
    func time(_ x: CGFloat) -> Double { min(max(Double((x - Self.handle) / track), 0), 1) * duration }

    /// The shortest part that the user can select with the handles.
    var shortest: Double { min(0.1, duration) }

    /// The item below the pointer. Each handle reacts some points outside its visible part.
    func target(at x: CGFloat, start: Double, end: Double) -> Target {
        let left = self.x(start) - Self.handle / 2, right = self.x(end) + Self.handle / 2
        let (toLeft, toRight) = (abs(x - left), abs(x - right))
        guard min(toLeft, toRight) <= Self.handle / 2 + 5 else { return .position }
        return toLeft < toRight ? .start : .end
    }
}

/// Plays only the selected part.
@MainActor @Observable
final class TrimPlayer {
    let player = AVPlayer()
    private(set) var position = 0.0
    private(set) var isPlaying = false
    @ObservationIgnored private var observer: Any?
    @ObservationIgnored private var rateObserver: NSKeyValueObservation?
    @ObservationIgnored private var isSeeking = false
    @ObservationIgnored private var next: Double?

    init() {
        observer = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 30), queue: .main) { [weak self] time in
            MainActor.assumeIsolated { self?.update(time.seconds) }
        }
        // The player stops by itself at the end of the part, and when the panel closes.
        rateObserver = player.observe(\.rate) { [weak self] _, _ in
            Task { @MainActor in self?.updateIsPlaying() }
        }
    }

    isolated deinit { if let observer { player.removeTimeObserver(observer) } }

    private func update(_ seconds: Double) {
        if !isSeeking, seconds.isFinite, seconds != position { position = seconds }
    }

    private func updateIsPlaying() {
        let playing = player.rate != 0
        if isPlaying != playing { isPlaying = playing }
    }

    func load(_ asset: AVURLAsset?) {
        player.replaceCurrentItem(with: asset.map(AVPlayerItem.init))
        position = 0
    }

    func pause() {
        player.pause()
        isPlaying = false
    }

    func toggle(from start: Double, to end: Double) {
        if player.rate != 0 { pause(); return }
        player.currentItem?.forwardPlaybackEndTime = Trimmer.time(end)
        // At the end, play from the start again.
        if position < start - 0.02 || position >= end - 0.05 { seek(start) }
        player.play()
        isPlaying = true
    }

    /// A drag asks for many positions. Only the newest one waits, thus the picture follows the pointer.
    func seek(_ seconds: Double) {
        position = seconds
        next = seconds
        guard !isSeeking else { return }
        seekToNext()
    }

    private func seekToNext() {
        guard let target = next else { return }
        next = nil
        isSeeking = true
        player.seek(to: Trimmer.time(target), toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
            Task { @MainActor in
                self?.isSeeking = false
                self?.seekToNext()
            }
        }
    }
}

/// The pictures or the sound levels that the strip shows.
enum TrimContents {
    static let pictureHeight: CGFloat = 46

    /// The pictures come in sequence, because some long videos are slow.
    static func pictures(_ asset: AVURLAsset, duration: Double, count: Int, onPicture: @MainActor (Int, CGImage) -> Void) async {
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 240, height: 120)
        for index in 0..<count {
            guard !Task.isCancelled else { return }
            let time = Trimmer.time(duration * (Double(index) + 0.5) / Double(count))
            if let picture = try? await generator.image(at: time).image { await onPicture(index, picture) }
        }
    }

    /// The loudest sample in each of `count` equal parts, from 0 to 1.
    static func levels(_ asset: AVURLAsset, duration: Double, count: Int) async throws -> [Float] {
        guard duration > 0, let track = try await asset.loadTracks(withMediaType: .audio).first else { return [] }
        return try await onOwnThread { checkCancelled in
            let rate = 8_000.0
            let reader = try AVAssetReader(asset: asset)
            let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
                AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: rate, AVNumberOfChannelsKey: 1,
                AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false,
            ])
            output.alwaysCopiesSampleData = false
            guard reader.canAdd(output) else { return [] }
            reader.add(output)
            guard reader.startReading() else { throw reader.error ?? Problem("The sound could not be read.") }
            defer { reader.cancelReading() }
            var levels = [Float](repeating: 0, count: count)
            let perPart = max(duration * rate / Double(count), 1)
            var frame = 0
            while let sample = output.copyNextSampleBuffer() {
                try checkCancelled()
                try sample.dataBuffer?.withContiguousStorage { bytes in
                    let samples = bytes.bindMemory(to: Int16.self)
                    for value in samples {
                        let part = min(Int(Double(frame) / perPart), count - 1)
                        levels[part] = max(levels[part], abs(Float(value)) / 32_768)
                        frame += 1
                    }
                }
            }
            return levels
        }
    }
}

/// The full recording in one strip, with a handle at the start and at the end of the part to keep.
struct TrimStrip: View {
    static let height: CGFloat = 52

    let duration: Double
    let pictures: [CGImage?]
    let levels: [Float]
    @Binding var start: Double
    @Binding var end: Double
    let position: Double
    /// The user moved a handle or the position line. The preview must show this time.
    let onSeek: (Double) -> Void

    @Environment(ToolkitContext.self) private var context
    @ViewState private var target: TrimScale.Target?
    /// The distance from the pointer to the edge at the start of the drag. Without it, the handle would jump.
    @ViewState private var grip: CGFloat = 0

    private static let yellow = Color(red: 1, green: 0.8, blue: 0.04)

    var body: some View {
        GeometryReader { area in
            let scale = TrimScale(width: area.size.width, duration: duration)
            let (left, right) = (scale.x(start), scale.x(end))
            ZStack(alignment: .topLeading) {
                contents.frame(width: max(area.size.width - 2 * TrimScale.handle, 1), height: TrimContents.pictureHeight)
                    .clipped().offset(x: TrimScale.handle, y: 3)
                // The parts that the cut removes.
                Color.black.opacity(0.62).frame(width: max(left - TrimScale.handle, 0)).offset(x: TrimScale.handle)
                Color.black.opacity(0.62).frame(width: max(area.size.width - TrimScale.handle - right, 0)).offset(x: right)
                frame(width: right - left + 2 * TrimScale.handle).offset(x: left - TrimScale.handle)
                Capsule().fill(.white).frame(width: 3, height: Self.height).shadow(color: .black.opacity(0.6), radius: 1)
                    .offset(x: scale.x(min(max(position, start), end)) - 1.5)
                    .opacity(target == .start || target == .end ? 0 : 1)
            }
            // Without this, the size follows the selected part. Then the pointer could not use the full strip.
            .frame(width: area.size.width, height: Self.height, alignment: .topLeading)
            .contentShape(.rect)
            .gesture(drag(scale))
            .accessibilityElement(children: .ignore)
            .accessibilityChildren {
                edge("Start", $start, range: 0...max(end - scale.shortest, 0))
                edge("End", $end, range: min(start + scale.shortest, duration)...duration)
            }
        }
        .frame(height: Self.height)
        .background(Style.fillField, in: .rect(cornerRadius: 8))
        .onDisappear { if target != nil { finish() } }
    }

    @ViewBuilder private var contents: some View {
        if pictures.isEmpty {
            Canvas { canvas, size in
                guard !levels.isEmpty else { return }
                let step = size.width / CGFloat(levels.count)
                var bars = Path()
                for (index, level) in levels.enumerated() {
                    let height = max(CGFloat(level) * (size.height - 6), 2)
                    bars.addRoundedRect(in: CGRect(x: (CGFloat(index) + 0.2) * step, y: (size.height - height) / 2, width: step * 0.6, height: height),
                                        cornerSize: CGSize(width: step * 0.3, height: step * 0.3))
                }
                canvas.fill(bars, with: .color(Style.textAccent))
            }
        } else {
            HStack(spacing: 0) {
                ForEach(pictures.indices, id: \.self) { index in
                    Color.white.opacity(0.06).overlay {
                        if let picture = pictures[index] { Image(decorative: picture, scale: 1).resizable().scaledToFill() }
                    }
                    .clipped()
                }
            }
        }
    }

    private func frame(width: CGFloat) -> some View {
        let hole = CGRect(x: TrimScale.handle, y: 3, width: max(width - 2 * TrimScale.handle, 0), height: TrimContents.pictureHeight)
        return ZStack {
            Path { path in
                path.addRoundedRect(in: CGRect(x: 0, y: 0, width: width, height: Self.height), cornerSize: CGSize(width: 7, height: 7))
                path.addRect(hole)
            }
            .fill(Self.yellow, style: FillStyle(eoFill: true))
            HStack {
                grab
                Spacer(minLength: 0)
                grab
            }
        }
        .frame(width: width, height: Self.height)
    }

    private var grab: some View {
        Capsule().fill(.black.opacity(0.55)).frame(width: 2.5, height: 16).frame(width: TrimScale.handle)
    }

    private func drag(_ scale: TrimScale) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { value in
                if target == nil {
                    let found = scale.target(at: value.startLocation.x, start: start, end: end)
                    target = found
                    grip = switch found {
                    case .start: scale.x(start) - value.startLocation.x
                    case .end: scale.x(end) - value.startLocation.x
                    case .position: 0
                    }
                    context.notch.hold(NotchStore.drag)
                    // A click on a handle without a movement changes nothing.
                    if found != .position { return }
                }
                let time = scale.time(value.location.x + grip)
                switch target {
                case .start:
                    start = min(time, max(end - scale.shortest, 0))
                    onSeek(start)
                case .end:
                    end = max(time, min(start + scale.shortest, duration))
                    onSeek(end)
                default: onSeek(min(max(time, start), end))
                }
            }
            .onEnded { _ in finish() }
    }

    private func finish() {
        target = nil
        context.notch.release(NotchStore.drag)
    }

    private func edge(_ name: String, _ value: Binding<Double>, range: ClosedRange<Double>) -> some View {
        Slider(value: Binding { min(max(value.wrappedValue, range.lowerBound), range.upperBound) } set: { value.wrappedValue = $0; onSeek($0) }, in: range) { Text(name) }
            .accessibilityValue(MediaTime.exact(value.wrappedValue))
    }
}
