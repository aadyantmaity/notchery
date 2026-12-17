import Core
import CLame
import Foundation

struct MediaTags: Equatable, Sendable {
    var title: String?
    var artist: String?
    var album: String?
}

/// A small wrapper around LAME. It accepts sound in parts and returns MP3 data.
final class MP3Encoder {
    /// The only sample rates of MP3.
    static let sampleRates = [8_000, 11_025, 12_000, 16_000, 22_050, 24_000, 32_000, 44_100, 48_000]

    /// The sample rate of the MP3. It stays the same if MP3 permits it. If not, this is the nearest rate with the
    /// smallest loss.
    static func sampleRate(for source: Double) -> Int {
        let rate = Int(source.rounded())
        if sampleRates.contains(rate) { return rate }
        // 88.2 and 176.4 kHz are multiples of 44.1.
        if rate > 48_000 { return rate % 44_100 == 0 ? 44_100 : 48_000 }
        return sampleRates.first { $0 >= rate } ?? 48_000
    }

    private let lame: lame_t
    private let channels: Int
    private var buffer: [UInt8] = []

    init(sampleRate: Int, channels: Int, kilobits: Int, tags: MediaTags = .init()) throws {
        guard let lame = lame_init() else { throw Problem("The MP3 encoder could not start.") }
        self.lame = lame
        self.channels = channels
        // Debug builds of LAME print thousands of lines.
        lame_set_errorf(lame, nil)
        lame_set_debugf(lame, nil)
        lame_set_msgf(lame, nil)
        lame_set_in_samplerate(lame, Int32(sampleRate))
        lame_set_out_samplerate(lame, Int32(sampleRate))
        lame_set_num_channels(lame, Int32(channels))
        lame_set_mode(lame, channels == 1 ? MONO : JOINT_STEREO)
        lame_set_VBR(lame, vbr_off)
        // Low sample rates have lower limits. Then LAME uses the maximum that they permit.
        lame_set_brate(lame, Int32(kilobits))
        lame_set_quality(lame, 3)
        // Contains the exact length. Thus players do not estimate it, and do not add silence at the ends.
        lame_set_bWriteVbrTag(lame, 1)
        lame_set_write_id3tag_automatic(lame, 0)
        id3tag_init(lame)
        id3tag_v2_only(lame)
        for (id, value) in [("TIT2", tags.title), ("TPE1", tags.artist), ("TALB", tags.album)] {
            guard let value, !value.isEmpty else { continue }
            // LAME reads UTF-16 that starts with a byte order mark and ends with a zero.
            _ = id3tag_set_textinfo_utf16(lame, id, [0xFEFF] + Array(value.utf16) + [0])
        }
        // `deinit` also runs after this error, and closes the encoder.
        guard lame_init_params(lame) >= 0 else { throw Problem("The MP3 encoder does not accept this sound.") }
    }

    deinit { lame_close(lame) }

    /// This goes at the start of the file.
    func tagData() -> Data {
        let size = lame_get_id3v2_tag(lame, nil, 0)
        guard size > 0 else { return Data() }
        var bytes = [UInt8](repeating: 0, count: size)
        let written = lame_get_id3v2_tag(lame, &bytes, size)
        return Data(bytes.prefix(written))
    }

    /// `samples` has one value for each channel at each moment, from -1 to 1.
    func encode(_ samples: UnsafeBufferPointer<Float>) throws -> Data {
        let frames = samples.count / channels
        guard frames > 0, let start = samples.baseAddress else { return Data() }
        // The size from the documentation of LAME.
        let needed = frames * 5 / 4 + 7_200
        if buffer.count < needed { buffer = [UInt8](repeating: 0, count: needed) }
        let count = channels == 1
            ? lame_encode_buffer_ieee_float(lame, start, start, Int32(frames), &buffer, Int32(buffer.count))
            : lame_encode_buffer_interleaved_ieee_float(lame, start, Int32(frames), &buffer, Int32(buffer.count))
        guard count >= 0 else { throw Problem("The MP3 encoder stopped with error \(count).") }
        return Data(buffer.prefix(Int(count)))
    }

    /// The last part of the sound. After this, you cannot encode more sound.
    func finish() throws -> Data {
        if buffer.count < 7_200 { buffer = [UInt8](repeating: 0, count: 7_200) }
        let count = lame_encode_flush(lame, &buffer, Int32(buffer.count))
        guard count >= 0 else { throw Problem("The MP3 encoder stopped with error \(count).") }
        return Data(buffer.prefix(Int(count)))
    }

    /// The first frame, with the correct length. It replaces the temporary frame immediately after `tagData()`.
    func lengthFrame() -> Data {
        var bytes = [UInt8](repeating: 0, count: 4_096)
        let count = lame_get_lametag_frame(lame, &bytes, bytes.count)
        return count > 0 && count <= bytes.count ? Data(bytes.prefix(count)) : Data()
    }
}
