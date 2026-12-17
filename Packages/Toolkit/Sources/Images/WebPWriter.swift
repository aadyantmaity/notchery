import Core
import Accelerate
import CoreGraphics
import Foundation
import ImageIO
import libwebp

/// ImageIO reads WebP but cannot write it.
enum WebPWriter {
    /// `onProgress` gets a value from 0 to 1. It returns false to stop the work.
    static func encode(
        _ image: CGImage, quality: Double, metadata: CGImageMetadata, onProgress: @escaping (Double) -> Bool = { _ in true }
    ) throws -> Data {
        let failure = Problem("This image could not be saved as WebP.")
        let size = PixelSize(width: image.width, height: image.height)
        guard let context = ImageDrawing.context(size, like: image, for: .webp), let space = context.colorSpace, let pixels = context.data else {
            throw Problem("There is not enough memory for this image.")
        }
        context.interpolationQuality = .none
        context.draw(image, in: CGRect(x: 0, y: 0, width: size.width, height: size.height))

        var config = WebPConfig()
        var picture = WebPPicture()
        guard WebPConfigInit(&config) != 0, WebPPictureInit(&picture) != 0 else { throw failure }
        defer { WebPPictureFree(&picture) }
        config.quality = Float(quality * 100)
        picture.width = Int32(size.width)
        picture.height = Int32(size.height)
        let stride = Int32(context.bytesPerRow)
        let bytes = pixels.assumingMemoryBound(to: UInt8.self)
        // `pixels` is memory of `context`.
        defer { withExtendedLifetime(context) {} }
        if image.hasAlpha {
            var buffer = vImage_Buffer(data: pixels, height: vImagePixelCount(size.height), width: vImagePixelCount(size.width), rowBytes: context.bytesPerRow)
            vImageUnpremultiplyData_RGBA8888(&buffer, &buffer, vImage_Flags(kvImageNoFlags))
            guard WebPPictureImportRGBA(&picture, bytes, stride) != 0 else { throw failure }
        } else {
            guard WebPPictureImportRGBX(&picture, bytes, stride) != 0 else { throw failure }
        }

        var memory = WebPMemoryWriter()
        WebPMemoryWriterInit(&memory)
        defer { WebPMemoryWriterClear(&memory) }
        let progress = Progress(onProgress)
        let didEncode = withUnsafeMutablePointer(to: &memory) { memory in
            picture.writer = WebPMemoryWrite
            picture.custom_ptr = UnsafeMutableRawPointer(memory)
            picture.user_data = Unmanaged.passUnretained(progress).toOpaque()
            picture.progress_hook = { percent, picture in
                guard let data = picture?.pointee.user_data else { return 1 }
                return Unmanaged<Progress>.fromOpaque(data).takeUnretainedValue().report(Double(percent) / 100) ? 1 : 0
            }
            return withExtendedLifetime(progress) { WebPEncode(&config, &picture) != 0 }
        }
        guard didEncode else {
            if picture.error_code == VP8_ENC_ERROR_USER_ABORT { throw CancellationError() }
            throw failure
        }
        let blocks = ImageMetadata.blocks(metadata)
        // An image without a profile is sRGB.
        let profile = space.name == CGColorSpace.sRGB ? nil : space.copyICCData() as Data?
        return try assemble(WebPData(bytes: memory.mem, size: memory.size),
                            chunks: [("ICCP", profile), ("EXIF", blocks.exif), ("XMP ", blocks.xmp)]) ?? { throw failure }()
    }

    private static func assemble(_ image: WebPData, chunks: [(name: String, data: Data?)]) -> Data? {
        guard let mux = WebPMuxNew() else { return nil }
        defer { WebPMuxDelete(mux) }
        var image = image
        guard WebPMuxSetImage(mux, &image, 1) == WEBP_MUX_OK else { return nil }
        for case let (name, data?) in chunks {
            let result = data.withUnsafeBytes { buffer in
                var chunk = WebPData(bytes: buffer.bindMemory(to: UInt8.self).baseAddress, size: buffer.count)
                return WebPMuxSetChunk(mux, name, &chunk, 1)
            }
            guard result == WEBP_MUX_OK else { return nil }
        }
        var output = WebPData()
        guard WebPMuxAssemble(mux, &output) == WEBP_MUX_OK, let bytes = output.bytes else { return nil }
        defer { WebPDataClear(&output) }
        return Data(bytes: bytes, count: output.size)
    }

    private final class Progress {
        let report: (Double) -> Bool
        init(_ report: @escaping (Double) -> Bool) { self.report = report }
    }
}
