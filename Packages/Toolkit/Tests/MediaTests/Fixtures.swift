@preconcurrency import AVFoundation
import CoreVideo
import VideoToolbox

/// Makes small films and sounds for tests. Each frame has its own brightness, thus a test can identify it.
struct Fixture {
    var size = CGSize(width: 320, height: 240)
    var fps: Double = 30
    var seconds = 2.0
    var video: AVVideoCodecType? = .h264
    var isHDR = false
    var transform = CGAffineTransform.identity
    var keyframeEvery = 30
    var fileType = AVFileType.mov
    var channels = 1
    var rate = 44_100.0
    /// 0 for no sound.
    var audioTracks = 1
    var audioFormat = kAudioFormatMPEG4AAC
    var loudChannels: Set<Int>? = nil
    var audioStart = 0.0
    var metadata: [AVMetadataItem] = []

    static func brightness(_ frame: Int) -> Double { 0.15 + 0.7 * Double(frame % 60) / 60 }

    static func pixelBuffer(_ size: CGSize, brightness: Double, isHDR: Bool = false) -> CVPixelBuffer {
        var made: CVPixelBuffer?
        let format = isHDR ? kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange : kCVPixelFormatType_32BGRA
        CVPixelBufferCreate(nil, Int(size.width), Int(size.height), format,
                            [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &made)
        let buffer = made!
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        if isHDR {
            for plane in 0..<2 {
                let base = CVPixelBufferGetBaseAddressOfPlane(buffer, plane)!.assumingMemoryBound(to: UInt16.self)
                let count = CVPixelBufferGetBytesPerRowOfPlane(buffer, plane) / 2 * CVPixelBufferGetHeightOfPlane(buffer, plane)
                let value = plane == 0 ? UInt16(64 + brightness * 876) : 512
                for index in 0..<count { base[index] = value << 6 }
            }
            CVBufferSetAttachment(buffer, kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_2020, .shouldPropagate)
            CVBufferSetAttachment(buffer, kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_ITU_R_2100_HLG, .shouldPropagate)
            CVBufferSetAttachment(buffer, kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_2020, .shouldPropagate)
        } else {
            memset(CVPixelBufferGetBaseAddress(buffer)!, Int32(brightness * 255), CVPixelBufferGetDataSize(buffer))
        }
        return buffer
    }

    static func sound(
        from start: Double, frames: Int, rate: Double, channels: Int, loud: Set<Int>? = nil, amplitude: Float = 0.5, clockStart: CMTime = .zero
    ) -> CMSampleBuffer {
        var description = AudioStreamBasicDescription(
            mSampleRate: rate, mFormatID: kAudioFormatLinearPCM, mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
            mBytesPerPacket: UInt32(4 * channels), mFramesPerPacket: 1, mBytesPerFrame: UInt32(4 * channels),
            mChannelsPerFrame: UInt32(channels), mBitsPerChannel: 32, mReserved: 0)
        var format: CMAudioFormatDescription?
        var layout = AudioChannelLayout()
        layout.mChannelLayoutTag = channels == 6 ? kAudioChannelLayoutTag_MPEG_5_1_A : channels == 2 ? kAudioChannelLayoutTag_Stereo
            : channels == 1 ? kAudioChannelLayoutTag_Mono : kAudioChannelLayoutTag_DiscreteInOrder | UInt32(channels)
        CMAudioFormatDescriptionCreate(
            allocator: nil, asbd: &description, layoutSize: MemoryLayout<AudioChannelLayout>.size, layout: &layout,
            magicCookieSize: 0, magicCookie: nil, extensions: nil, formatDescriptionOut: &format)
        var samples = [Float](repeating: 0, count: frames * channels)
        for frame in 0..<frames {
            let value = amplitude * Float(sin((start * rate + Double(frame)) / rate * 2 * .pi * 440))
            for channel in 0..<channels where loud?.contains(channel) ?? true { samples[frame * channels + channel] = value }
        }
        var block: CMBlockBuffer?
        let bytes = samples.count * 4
        CMBlockBufferCreateWithMemoryBlock(
            allocator: nil, memoryBlock: nil, blockLength: bytes, blockAllocator: nil, customBlockSource: nil, offsetToData: 0,
            dataLength: bytes, flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block)
        CMBlockBufferReplaceDataBytes(with: samples, blockBuffer: block!, offsetIntoDestination: 0, dataLength: bytes)
        var buffer: CMSampleBuffer?
        CMAudioSampleBufferCreateReadyWithPacketDescriptions(
            allocator: nil, dataBuffer: block!, formatDescription: format!, sampleCount: frames,
            presentationTimeStamp: clockStart + CMTime(seconds: start, preferredTimescale: CMTimeScale(rate)),
            packetDescriptions: nil, sampleBufferOut: &buffer)
        return buffer!
    }

    static func videoSample(_ picture: CVPixelBuffer, at time: CMTime) -> CMSampleBuffer {
        var format: CMVideoFormatDescription?
        CMVideoFormatDescriptionCreateForImageBuffer(allocator: nil, imageBuffer: picture, formatDescriptionOut: &format)
        var timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: time, decodeTimeStamp: .invalid)
        var sample: CMSampleBuffer?
        CMSampleBufferCreateReadyWithImageBuffer(
            allocator: nil, imageBuffer: picture, formatDescription: format!, sampleTiming: &timing, sampleBufferOut: &sample)
        return sample!
    }

    func write(to url: URL) async throws {
        let writer = try AVAssetWriter(outputURL: url, fileType: fileType)
        writer.metadata = metadata
        var videoInput: AVAssetWriterInput?
        var adaptor: AVAssetWriterInputPixelBufferAdaptor?
        if let video {
            var settings: [String: Any] = [AVVideoCodecKey: video, AVVideoWidthKey: size.width, AVVideoHeightKey: size.height]
            if video == .h264 || video == .hevc {
                var compression: [String: Any] = [AVVideoMaxKeyFrameIntervalKey: keyframeEvery, AVVideoExpectedSourceFrameRateKey: fps]
                if isHDR { compression[AVVideoProfileLevelKey] = kVTProfileLevel_HEVC_Main10_AutoLevel }
                settings[AVVideoCompressionPropertiesKey] = compression
            }
            if isHDR {
                settings[AVVideoColorPropertiesKey] = [
                    AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_2020, AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_2100_HLG,
                    AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_2020]
            }
            let input = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
            input.transform = transform
            input.mediaTimeScale = 60_000
            videoInput = input
            adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input)
            writer.add(input)
        }
        var audioInputs: [AVAssetWriterInput] = []
        for _ in 0..<audioTracks {
            var settings: [String: Any] = [AVFormatIDKey: audioFormat, AVSampleRateKey: rate, AVNumberOfChannelsKey: channels]
            if audioFormat == kAudioFormatLinearPCM {
                settings.merge([AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false,
                                AVLinearPCMIsNonInterleaved: false]) { $1 }
            }
            if channels > 2 {
                var layout = AudioChannelLayout()
                layout.mChannelLayoutTag = kAudioChannelLayoutTag_AAC_5_1
                settings[AVChannelLayoutKey] = Data(bytes: &layout, count: MemoryLayout<AudioChannelLayout>.size)
            }
            let input = AVAssetWriterInput(mediaType: .audio, outputSettings: settings)
            writer.add(input)
            audioInputs.append(input)
        }
        guard writer.startWriting() else { throw writer.error! }
        writer.startSession(atSourceTime: .zero)
        let frameCount = Int((seconds * fps).rounded())
        var frame = 0
        var times = [Double](repeating: audioStart, count: audioInputs.count)
        // The writer accepts one type at a time. Thus this supplies the type that the writer is ready for.
        while (videoInput != nil && frame < frameCount) || times.contains(where: { $0 < seconds }) {
            var progressed = false
            if let videoInput, let adaptor, frame < frameCount, videoInput.isReadyForMoreMediaData {
                let buffer = Self.pixelBuffer(size, brightness: Self.brightness(frame), isHDR: isHDR)
                let time = CMTime(value: CMTimeValue((Double(frame) * 60_000 / fps).rounded()), timescale: 60_000)
                guard adaptor.append(buffer, withPresentationTime: time) else { throw writer.error! }
                frame += 1
                if frame == frameCount { videoInput.markAsFinished() }
                progressed = true
            }
            for (index, input) in audioInputs.enumerated() where times[index] < seconds && input.isReadyForMoreMediaData {
                let count = min(4_410, Int(((seconds - times[index]) * rate).rounded()))
                if count > 0 {
                    let sound = Self.sound(from: times[index], frames: count, rate: rate, channels: channels, loud: loudChannels)
                    guard input.append(sound) else { throw writer.error! }
                }
                times[index] = count > 0 ? times[index] + Double(count) / rate : seconds
                if times[index] >= seconds - 0.5 / rate { times[index] = seconds; input.markAsFinished() }
                progressed = true
            }
            if writer.status == .failed { throw writer.error! }
            if !progressed { try await Task.sleep(for: .milliseconds(2)) }
        }
        writer.endSession(atSourceTime: CMTime(seconds: seconds, preferredTimescale: 60_000))
        await writer.finishWriting()
        if writer.status != .completed { throw writer.error! }
    }
}
