import Core
import Foundation
import ImageIO
import UniformTypeIdentifiers

struct PixelSize: Equatable, Sendable {
    var width: Int
    var height: Int
    var longest: Int { max(width, height) }
    var turned: PixelSize { PixelSize(width: height, height: width) }
    var text: String { "\(width.formatted()) × \(height.formatted())" }
}

/// The data about an image file that is available without a decode of its pixels.
struct ImageInfo: Equatable, Sendable {
    var kind: ImageKind
    /// The size in the file, before rotation.
    var storedSize: PixelSize
    var orientation = CGImagePropertyOrientation.up
    var bitsPerComponent = 8
    var frames = 1
    /// The picture to use when the file contains more than one.
    var index = 0
    var hasLocation = false
    var fileSize = 0
    /// An SVG that refers to other files. The app never loads those files.
    var hasMissingLinks = false

    /// The visible size, after rotation.
    var size: PixelSize { orientation.isTurned ? storedSize.turned : storedSize }

    var isAnimated: Bool {
        guard frames > 1, case .raster(let type) = kind else { return false }
        return [.gif, .webP, .png, UTType("public.heics")].contains(type)
    }

    /// The app refuses an image that needs more memory than this.
    static let memoryLimit = 1 << 30

    static func memory(_ size: PixelSize, bitsPerComponent: Int) -> Int {
        let (pixels, overflow) = size.width.multipliedReportingOverflow(by: size.height)
        guard !overflow, pixels < 1 << 48 else { return .max }
        return pixels * 4 * max((bitsPerComponent + 7) / 8, 1)
    }

    var memory: Int { Self.memory(storedSize, bitsPerComponent: bitsPerComponent) }

    static func read(_ url: URL) throws -> ImageInfo {
        let values: URLResourceValues
        do {
            // A symbolic link has its own type and size.
            values = try url.resolvingSymlinksInPath().resourceValues(forKeys: [.isRegularFileKey, .isDirectoryKey, .fileSizeKey])
        } catch { throw Problem("This file could not be found or opened.") }
        guard values.isDirectory != true else { throw Problem("This is a folder. Choose the images inside it.") }
        guard values.isRegularFile == true else { throw Problem.notAnImage }
        guard FileManager.default.isReadableFile(atPath: url.path) else {
            throw Problem("You do not have permission to open this file.")
        }
        guard let fileSize = values.fileSize, fileSize > 0 else { throw Problem("This file is empty.") }

        let options = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithURL(url as CFURL, options),
              let type = (CGImageSourceGetType(source) as String?).flatMap({ UTType($0) })
        else {
            guard SVGFile.isLikely(url) else { throw Problem.notAnImage }
            let svg = try SVGFile(url)
            return ImageInfo(kind: .svg, storedSize: svg.defaultSize, fileSize: fileSize, hasMissingLinks: svg.hasMissingLinks)
        }
        guard ImageKind.readable.contains(type) else {
            throw Problem("\(type.localizedDescription ?? "This kind of file") is not supported. Choose a JPG, PNG, HEIC, WebP, TIFF, GIF or SVG.")
        }
        let index = CGImageSourceGetPrimaryImageIndex(source)
        guard let properties = CGImageSourceCopyPropertiesAtIndex(source, index, options) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int, let height = properties[kCGImagePropertyPixelHeight] as? Int,
              width > 0, height > 0
        // ImageIO refuses some very large sizes by itself.
        else { throw Problem("This image is damaged, or too large to open.") }
        var info = ImageInfo(kind: .raster(type), storedSize: PixelSize(width: width, height: height))
        info.orientation = (properties[kCGImagePropertyOrientation] as? UInt32).flatMap(CGImagePropertyOrientation.init) ?? .up
        info.bitsPerComponent = properties[kCGImagePropertyDepth] as? Int ?? 8
        info.frames = CGImageSourceGetCount(source)
        info.index = index
        info.hasLocation = CGImageSourceCopyMetadataAtIndex(source, index, options).map(ImageMetadata.hasLocation) ?? false
        info.fileSize = fileSize
        guard info.memory <= memoryLimit else {
            throw Problem("Too large to open safely: \(info.storedSize.text) pixels.")
        }
        return info
    }
}

extension CGImagePropertyOrientation {
    /// Tells if the width and the height change places.
    var isTurned: Bool { rawValue >= 5 }
}

/// If a file is incomplete, ImageIO fills the missing part with gray and frequently reports no error.
/// The structure of the file shows where it must end.
enum CompletenessCheck {
    static func isCutShort(_ data: Data, type: UTType) -> Bool {
        let data = data.startIndex == 0 ? data : Data(data)
        switch type {
        case .jpeg: return !jpegReachesEnd(data)
        case .png: return !pngReachesEnd(data)
        case .heic, .heif, UTType("public.heics"): return !boxesFit(data)
        case .webP:
            guard data.count >= 12 else { return true }
            let size = (0..<4).reduce(0) { $0 | Int(data[4 + $1]) << (8 * $1) }
            return size + 8 > data.count
        default: return false
        }
    }

    private static func bigEndian(_ data: Data, at offset: Int, bytes: Int) -> UInt64 {
        data[offset..<offset + bytes].reduce(0) { $0 << 8 | UInt64($1) }
    }

    /// Other data can follow the end marker, such as a second picture.
    private static func jpegReachesEnd(_ data: Data) -> Bool {
        data.withUnsafeBytes { bytes in
            var offset = 2
            while offset + 1 < bytes.count {
                guard let found = memchr(bytes.baseAddress! + offset, 0xFF, bytes.count - 1 - offset) else { return false }
                offset = UnsafeRawPointer(found) - bytes.baseAddress!
                switch bytes[offset + 1] {
                case 0xD9: return true
                // A part of the picture data, or padding.
                case 0xFF: offset += 1
                case 0x00, 0x01, 0xD0...0xD8: offset += 2
                default:
                    guard offset + 3 < bytes.count else { return false }
                    offset += 2 + max(Int(bytes[offset + 2]) << 8 | Int(bytes[offset + 3]), 2)
                }
            }
            return false
        }
    }

    private static func pngReachesEnd(_ data: Data) -> Bool {
        var offset = 8
        while offset + 12 <= data.count {
            let length = Int(bigEndian(data, at: offset, bytes: 4))
            guard offset + 12 + length <= data.count else { return false }
            if data[offset + 4..<offset + 8].elementsEqual("IEND".utf8) { return true }
            offset += 12 + length
        }
        return false
    }

    private static func boxesFit(_ data: Data) -> Bool {
        var offset = 0
        while offset + 8 <= data.count {
            var length = bigEndian(data, at: offset, bytes: 4)
            if length == 0 { return true }
            if length == 1 {
                guard offset + 16 <= data.count else { return false }
                length = bigEndian(data, at: offset + 8, bytes: 8)
            }
            guard length >= 8, length <= UInt64(data.count - offset) else { return false }
            offset += Int(length)
        }
        return offset == data.count
    }
}
