import Core
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import Images

/// A folder that goes away when the test ends.
final class Scratch {
    let url: URL
    init() throws {
        url = FileManager.default.temporaryDirectory.appending(path: "ImagesTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }
    deinit { try? FileManager.default.removeItem(at: url) }

    func file(_ name: String, _ data: Data) throws -> URL {
        let file = url.appending(path: name)
        try data.write(to: file)
        return file
    }
    var names: [String] { ((try? FileManager.default.contentsOfDirectory(atPath: url.path)) ?? []).sorted() }
}

typealias RGBA = SIMD4<Float>

enum Sample {
    static let p3 = CGColorSpace(name: CGColorSpace.displayP3)!
    static let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!
    /// A red color that only Display P3 can show.
    static let vividRed = RGBA(1, 0, 0, 1)

    /// `color` gets the position from the top left.
    static func image(_ width: Int, _ height: Int, space: CGColorSpace = sRGB, bits: Int = 8, alpha: Bool = false,
                      _ color: (Int, Int) -> RGBA) -> CGImage {
        let context = canvas(width, height, space, bits: bits, alpha: alpha)
        for y in 0..<height {
            for x in 0..<width {
                let c = color(x, y)
                context.setFillColor(CGColor(colorSpace: space, components: [CGFloat(c.x), CGFloat(c.y), CGFloat(c.z), CGFloat(c.w)])!)
                context.fill(CGRect(x: x, y: height - 1 - y, width: 1, height: 1))
            }
        }
        return context.makeImage()!
    }

    static func canvas(_ width: Int, _ height: Int, _ space: CGColorSpace, bits: Int = 8, alpha: Bool = false) -> CGContext {
        let info = (alpha ? CGImageAlphaInfo.premultipliedLast : .noneSkipLast).rawValue | (bits == 16 ? CGBitmapInfo.byteOrder16Little.rawValue : 0)
        return CGContext(data: nil, width: width, height: height, bitsPerComponent: bits, bytesPerRow: 0, space: space, bitmapInfo: info)!
    }

    /// Four quarters in red, green, blue and white. They start at the top left and go row by row.
    static func quarters(_ width: Int = 80, _ height: Int = 60, space: CGColorSpace = sRGB, bits: Int = 8) -> CGImage {
        let context = canvas(width, height, space, bits: bits)
        for (index, color) in corners.enumerated() {
            context.setFillColor(CGColor(colorSpace: space, components: [CGFloat(color.x), CGFloat(color.y), CGFloat(color.z), 1])!)
            context.fill(CGRect(x: index % 2 * width / 2, y: index < 2 ? height / 2 : 0, width: width / 2, height: height / 2))
        }
        return context.makeImage()!
    }
    static let corners = [RGBA(1, 0, 0, 1), RGBA(0, 1, 0, 1), RGBA(0, 0, 1, 1), RGBA(1, 1, 1, 1)]

    /// This has too much detail for good compression.
    static func noise(_ width: Int, _ height: Int) -> CGImage {
        var seed: UInt32 = 1
        let context = canvas(width, height, sRGB)
        let bytes = context.data!.assumingMemoryBound(to: UInt8.self)
        for index in 0..<context.bytesPerRow * height {
            seed = seed &* 1_664_525 &+ 1_013_904_223
            bytes[index] = UInt8(seed >> 24)
        }
        return context.makeImage()!
    }

    static func data(_ images: [CGImage], _ type: UTType, properties: [CFString: Any] = [:], metadata: CGImageMetadata? = nil) throws -> Data {
        if type == .webP {
            let source = try data(images, .jpeg, properties: properties, metadata: metadata)
            let tags = metadata ?? CGImageSourceCopyMetadataAtIndex(CGImageSourceCreateWithData(source as CFData, nil)!, 0, nil)
            return try WebPWriter.encode(images[0], quality: 0.95, metadata: tags ?? CGImageMetadataCreateMutable())
        }
        let data = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(data, type.identifier as CFString, images.count, nil))
        for image in images {
            if let metadata { CGImageDestinationAddImageAndMetadata(destination, image, metadata, properties as CFDictionary) }
            else { CGImageDestinationAddImage(destination, image, properties as CFDictionary) }
        }
        try #require(CGImageDestinationFinalize(destination))
        return data as Data
    }

    static func svg(_ body: String, size: String = "width='100' height='50'") -> Data {
        Data("<svg xmlns='http://www.w3.org/2000/svg' xmlns:xlink='http://www.w3.org/1999/xlink' \(size)>\(body)</svg>".utf8)
    }
}

/// A file that the test reads again to examine its contents.
struct Opened {
    let image: CGImage
    let properties: [CFString: Any]
    let metadata: CGImageMetadata?
    let type: String
    let bytes: Data
    let frames: Int

    init(_ url: URL) throws { try self.init(Data(contentsOf: url)) }

    init(_ data: Data) throws {
        let source = try #require(CGImageSourceCreateWithData(data as CFData, nil))
        image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] ?? [:]
        metadata = CGImageSourceCopyMetadataAtIndex(source, 0, nil)
        type = CGImageSourceGetType(source)! as String
        frames = CGImageSourceGetCount(source)
        bytes = data
    }

    var size: PixelSize { PixelSize(width: image.width, height: image.height) }
    var orientation: Int { properties[kCGImagePropertyOrientation] as? Int ?? 1 }
    var profile: String? { properties[kCGImagePropertyProfileName] as? String }
    var depth: Int? { properties[kCGImagePropertyDepth] as? Int }

    /// The color at a position from 0 to 1, from the top left, without premultiplied alpha.
    func color(_ x: Double, _ y: Double, in space: CGColorSpace = Sample.sRGB) -> RGBA {
        var pixel = RGBA()
        withUnsafeMutableBytes(of: &pixel) { buffer in
            let context = CGContext(data: buffer.baseAddress, width: 1, height: 1, bitsPerComponent: 32, bytesPerRow: 16, space: space,
                                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.floatComponents.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!
            context.interpolationQuality = .none
            let left = (x * Double(image.width)).rounded(.down), top = (y * Double(image.height)).rounded(.down)
            context.draw(image, in: CGRect(x: -left, y: -(Double(image.height) - 1 - top), width: Double(image.width), height: Double(image.height)))
        }
        return pixel.w > 0 ? RGBA(pixel.x / pixel.w, pixel.y / pixel.w, pixel.z / pixel.w, pixel.w) : pixel
    }

    var corners: [RGBA] { [color(0.25, 0.25), color(0.75, 0.25), color(0.25, 0.75), color(0.75, 0.75)] }

    /// All tags, also the tags in other tags.
    var tags: [String: String] {
        guard let metadata else { return [:] }
        var tags: [String: String] = [:]
        CGImageMetadataEnumerateTagsUsingBlock(metadata, nil, [kCGImageMetadataEnumerateRecursively: true] as CFDictionary) { path, tag in
            tags[path as String] = CGImageMetadataTagCopyValue(tag).map { "\($0)" } ?? ""
            return true
        }
        return tags
    }
}

func isClose(_ a: RGBA, _ b: RGBA, _ tolerance: Float = 0.04) -> Bool { (a - b).max() <= tolerance && (b - a).max() <= tolerance }
func isClose(_ a: [RGBA], _ b: [RGBA], _ tolerance: Float = 0.04) -> Bool { a.count == b.count && zip(a, b).allSatisfy { isClose($0, $1, tolerance) } }

@discardableResult
func run(_ file: URL, _ action: ImageRecipe.Action, removingLocation: Bool = false) async throws -> ImageOutcome {
    try await ImageWork.run(file, ImageRecipe(action: action, removesLocation: removingLocation), FileJobContext())
}

func result(_ file: URL, _ action: ImageRecipe.Action, removingLocation: Bool = false) async throws -> Opened {
    try Opened(#require(try await run(file, action, removingLocation: removingLocation).file))
}

func message(_ file: URL, _ action: ImageRecipe.Action = .convert(.png)) async -> String {
    do { return "No error: \(try await run(file, action))" } catch { return error.localizedDescription }
}

extension ImageOutcome {
    var reason: String? { if case .kept(let reason) = result { reason } else { nil } }
}
