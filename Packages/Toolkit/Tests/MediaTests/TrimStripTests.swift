import AVFoundation
import Core
import Foundation
import Testing
@testable import Media

struct TrimScaleTests {
    private let scale = TrimScale(width: 428, duration: 40)

    @Test func timesAndPositionsAgree() {
        #expect(scale.x(0) == 14 && scale.x(40) == 414)
        for time in [0, 0.5, 13.37, 40] { #expect(abs(scale.time(scale.x(time)) - time) < 0.0001) }
        #expect(scale.time(-500) == 0 && scale.time(5_000) == 40)
    }

    @Test func findsTheHandleBelowThePointer() {
        #expect(scale.target(at: 7, start: 0, end: 40) == .start)
        #expect(scale.target(at: 421, start: 0, end: 40) == .end)
        #expect(scale.target(at: 200, start: 0, end: 40) == .position)
        // The user can separate two handles that touch.
        let x = scale.x(20)
        #expect(scale.target(at: x - 7, start: 20, end: 20) == .start)
        #expect(scale.target(at: x + 7, start: 20, end: 20) == .end)
    }

    @Test func aFileWithoutALengthIsSafe() {
        let empty = TrimScale(width: 0, duration: 0)
        #expect(empty.x(3) == 14 && empty.time(50) == 0 && empty.shortest == 0)
    }
}

/// The sound is silent in its first half.
@Test func levelsFollowTheSound() async throws {
    try await withFolder { folder in
        let file = folder.appending(path: "a.wav")
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 2))
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 88_200))
        buffer.frameLength = 88_200
        for channel in 0..<2 {
            for frame in 0..<88_200 { buffer.floatChannelData![channel][frame] = frame < 44_100 ? 0 : 0.5 * Float(sin(Double(frame) * 0.06)) }
        }
        do {
            let output = try AVAudioFile(forWriting: file, settings: format.settings)
            try output.write(from: buffer)
        }
        let levels = try await TrimContents.levels(AVURLAsset(url: file), duration: 2, count: 20)
        #expect(levels.count == 20)
        #expect(levels.prefix(9).allSatisfy { $0 < 0.02 }, "\(levels)")
        // macOS makes the sound some decibels louder when it joins two channels.
        #expect(levels.suffix(9).allSatisfy { $0 > 0.4 && $0 < 0.8 }, "\(levels)")
    }
}

/// The preview plays only the selected part, and it can play that part again.
@Test @MainActor func previewPlaysOnlyTheSelectedPart() async throws {
    try await withFolder { folder in
        let file = folder.appending(path: "a.mov")
        try await Fixture(seconds: 3, audioTracks: 0).write(to: file)
        let playback = TrimPlayer()
        playback.load(AVURLAsset(url: file))
        for _ in 0..<300 where playback.player.currentItem?.status != .readyToPlay { try await Task.sleep(for: .milliseconds(10)) }
        for _ in 0..<2 {
            playback.toggle(from: 1, to: 1.5)
            #expect(playback.isPlaying)
            for _ in 0..<500 where playback.isPlaying { try await Task.sleep(for: .milliseconds(10)) }
            #expect(!playback.isPlaying)
            #expect(abs(playback.player.currentTime().seconds - 1.5) < 0.1, "\(playback.player.currentTime().seconds)")
        }
        // Only the last of many quick requests is important.
        for step in 0..<40 { playback.seek(Double(step) / 20) }
        for _ in 0..<300 where abs(playback.player.currentTime().seconds - 1.95) > 0.01 { try await Task.sleep(for: .milliseconds(10)) }
        #expect(abs(playback.player.currentTime().seconds - 1.95) < 0.01)
    }
}
