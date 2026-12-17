import CoreGraphics
import Foundation
import libwebp

/// ImageIO reads WebP, but it exchanges red and blue in some animated files (seen on macOS 27). Thus this code reads
/// those files.
enum WebPReader {
    static func firstFrame(_ data: Data, space: CGColorSpace) -> CGImage? {
        data.withUnsafeBytes { buffer -> CGImage? in
            var file = WebPData(bytes: buffer.bindMemory(to: UInt8.self).baseAddress, size: buffer.count)
            var options = WebPAnimDecoderOptions()
            guard WebPAnimDecoderOptionsInit(&options) != 0 else { return nil }
            options.color_mode = MODE_rgbA
            guard let decoder = WebPAnimDecoderNew(&file, &options) else { return nil }
            defer { WebPAnimDecoderDelete(decoder) }
            var info = WebPAnimInfo()
            var pixels: UnsafeMutablePointer<UInt8>?
            var time: Int32 = 0
            guard WebPAnimDecoderGetInfo(decoder, &info) != 0, WebPAnimDecoderGetNext(decoder, &pixels, &time) != 0, let pixels else { return nil }
            let width = Int(info.canvas_width), height = Int(info.canvas_height)
            guard let provider = CGDataProvider(data: Data(bytes: pixels, count: width * height * 4) as CFData) else { return nil }
            return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4, space: space,
                           bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue), provider: provider,
                           decode: nil, shouldInterpolate: true, intent: .defaultIntent)
        }
    }
}
