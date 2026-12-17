import Core
import CoreGraphics
import Foundation
import ImageIO

/// How to change the size of an image, and which part to keep.
struct Resizing: Equatable, Sendable {
    enum Size: Equatable, Sendable {
        case same
        /// This never makes the image larger.
        case longestSide(Int)
        case percent(Int)
        /// This cuts the image to the shape and never changes its proportions.
        case exact(PixelSize)
    }

    /// This turns the ratio for tall images. Thus 4:3 becomes 3:4.
    enum Shape: String, CaseIterable, Sendable {
        case original = "None", square = "1:1", fourThree = "4:3", threeTwo = "3:2", sixteenNine = "16:9"

        var ratio: Double? {
            switch self {
            case .original: nil
            case .square: 1
            case .fourThree: 4.0 / 3
            case .threeTwo: 3.0 / 2
            case .sixteenNine: 16.0 / 9
            }
        }
    }

    enum Anchor: Sendable { case start, center, end }

    var size = Size.same
    /// Not applicable to an exact size, which has its own shape.
    var shape = Shape.original
    var anchor = Anchor.center
}

/// The part of the upright image to keep, in pixels from its top left corner, and its final size.
struct DrawingPlan: Equatable, Sendable {
    var crop: CGRect
    var output: PixelSize

    init(whole size: PixelSize) {
        crop = CGRect(x: 0, y: 0, width: size.width, height: size.height)
        output = size
    }

    init(_ resizing: Resizing, source: PixelSize) {
        self.init(whole: source)
        let ratio: Double? = if case .exact(let size) = resizing.size {
            Double(size.width) / Double(size.height)
        } else {
            resizing.shape.ratio.map { source.height > source.width ? 1 / $0 : $0 }
        }
        if let ratio {
            let width = Double(source.width), height = Double(source.height)
            let kept = width / height > ratio
                ? CGSize(width: max((height * ratio).rounded(), 1), height: height)
                : CGSize(width: width, height: max((width / ratio).rounded(), 1))
            let share = switch resizing.anchor { case .start: 0.0; case .center: 0.5; case .end: 1.0 }
            crop = CGRect(x: ((width - kept.width) * share).rounded(.down), y: ((height - kept.height) * share).rounded(.down),
                          width: kept.width, height: kept.height)
        }
        let scale: Double
        switch resizing.size {
        case .same: scale = 1
        case .longestSide(let side): scale = min(Double(side) / max(crop.width, crop.height), 1)
        case .percent(let percent): scale = Double(percent) / 100
        case .exact(let size):
            output = size
            return
        }
        output = PixelSize(width: max(Int((crop.width * scale).rounded()), 1), height: max(Int((crop.height * scale).rounded()), 1))
    }

    func changes(_ source: PixelSize) -> Bool { self != DrawingPlan(whole: source) }
    func crops(_ source: PixelSize) -> Bool { crop.width != CGFloat(source.width) || crop.height != CGFloat(source.height) }

    /// The longest side to decode, or nil for the full image.
    func decodedSide(of source: PixelSize) -> Int? {
        let scale = max(Double(output.width) / crop.width, Double(output.height) / crop.height)
        // A cut part does not align with the pixels of a smaller version. Thus start from a version with more
        // detail.
        let needed = (Double(source.longest) * scale * (crops(source) ? 2 : 1)).rounded(.up)
        return needed < Double(source.longest) ? max(Int(needed), 1) : nil
    }
}

enum ImageDrawing {
    /// Turns, cuts, changes the size and fills in one step. The color profile and the 16-bit depth stay.
    static func draw(
        _ image: CGImage, orientation: CGImagePropertyOrientation, plan: DrawingPlan, source: PixelSize, for format: ImageFormat
    ) throws -> CGImage {
        let output = plan.output
        guard let context = context(output, like: image, for: format) else {
            throw Problem("There is not enough memory for this image.")
        }
        let bounds = CGRect(x: 0, y: 0, width: output.width, height: output.height)
        if format == .jpg {
            context.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
            context.fill(bounds)
        }
        let stored = PixelSize(width: image.width, height: image.height)
        // `image` can be a smaller version of the source of `plan`.
        let upright = orientation.isTurned ? stored.turned : stored
        let crop = CGRect(
            x: plan.crop.minX * CGFloat(upright.width) / CGFloat(source.width),
            y: plan.crop.minY * CGFloat(upright.height) / CGFloat(source.height),
            width: plan.crop.width * CGFloat(upright.width) / CGFloat(source.width),
            height: plan.crop.height * CGFloat(upright.height) / CGFloat(source.height))
        let isExact = crop.size == bounds.size && crop.origin == CGPoint(x: crop.minX.rounded(), y: crop.minY.rounded())
        context.interpolationQuality = isExact ? .none : .high
        context.scaleBy(x: bounds.width / crop.width, y: bounds.height / crop.height)
        context.translateBy(x: -crop.minX, y: -(CGFloat(upright.height) - crop.maxY))
        context.concatenate(orientation.uprighting(stored))
        context.draw(image, in: CGRect(x: 0, y: 0, width: stored.width, height: stored.height))
        guard let result = context.makeImage() else { throw Problem("There is not enough memory for this image.") }
        return result
    }

    /// A canvas with the colors of the image, as much as the new format permits.
    static func context(_ size: PixelSize, like image: CGImage, for format: ImageFormat) -> CGContext? {
        func make(_ space: CGColorSpace, bits: Int, _ alpha: CGImageAlphaInfo) -> CGContext? {
            let order = bits == 16 ? CGBitmapInfo.byteOrder16Little.rawValue : 0
            return CGContext(data: nil, width: size.width, height: size.height, bitsPerComponent: bits, bytesPerRow: 0,
                             space: space, bitmapInfo: alpha.rawValue | order)
        }
        let isOpaque = format == .jpg || !image.hasAlpha
        let bits = image.bitsPerComponent > 8 && (format == .png || format == .heic) ? 16 : 8
        let alpha = isOpaque ? CGImageAlphaInfo.noneSkipLast : .premultipliedLast
        let space = image.colorSpace
        switch space?.model {
        case .monochrome? where isOpaque && format != .webp:
            if let context = make(space!, bits: bits, .none) { return context }
        case .cmyk? where format == .jpg:
            if let context = make(space!, bits: 8, .none) { return context }
        case .rgb? where !image.isHDR:
            if let context = make(space!, bits: bits, alpha) { return context }
        default: break
        }
        let name = image.isHDR ? CGColorSpace.displayP3 : CGColorSpace.sRGB
        return CGColorSpace(name: name).flatMap { make($0, bits: bits, alpha) }
    }

    /// Tells if the background shows through a pixel. An alpha channel is not sufficient proof.
    static func hasTransparentPixels(_ image: CGImage) -> Bool {
        guard image.hasAlpha, let context = CGContext(
            data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width,
            space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.alphaOnly.rawValue)
        else { return false }
        context.interpolationQuality = .none
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        guard let data = context.data else { return false }
        let first = data.load(as: UInt8.self)
        // This compares the bytes with the same bytes, moved by one. The result tells if all bytes are equal.
        return first != 255 || memcmp(data, data + 1, context.bytesPerRow * image.height - 1) != 0
    }
}

extension CGImage {
    var hasAlpha: Bool {
        switch alphaInfo {
        case .none, .noneSkipFirst, .noneSkipLast: false
        default: true
        }
    }

    /// The image has an HDR color space. The app must change it to normal colors before it draws the image.
    var isHDR: Bool {
        colorSpace.map { CGColorSpaceUsesITUR_2100TF($0) || CGColorSpaceUsesExtendedRange($0) } ?? false
    }
}

extension CGImagePropertyOrientation {
    /// Moves an image of this stored size, at position zero, to an upright position at zero. The y axis points up.
    func uprighting(_ size: PixelSize) -> CGAffineTransform {
        let width = CGFloat(size.width), height = CGFloat(size.height)
        return switch self {
        case .up: .identity
        case .upMirrored: CGAffineTransform(a: -1, b: 0, c: 0, d: 1, tx: width, ty: 0)
        case .down: CGAffineTransform(a: -1, b: 0, c: 0, d: -1, tx: width, ty: height)
        case .downMirrored: CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: height)
        case .leftMirrored: CGAffineTransform(a: 0, b: -1, c: -1, d: 0, tx: height, ty: width)
        case .right: CGAffineTransform(a: 0, b: -1, c: 1, d: 0, tx: 0, ty: width)
        case .rightMirrored: CGAffineTransform(a: 0, b: 1, c: 1, d: 0, tx: 0, ty: 0)
        case .left: CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: height, ty: 0)
        }
    }
}
