import Core
import CoreImage.CIFilterBuiltins
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// A QR code as a grid of squares, without the empty border.
struct QRCode: Equatable, Sendable {
    /// The maximum content of the largest code, with the minimum error correction.
    static let mostBytes = 2953
    /// The standard makes an empty border of this width necessary.
    static let border = 4

    let size: Int
    /// The rows from the top. True is black.
    let modules: [Bool]

    init(_ text: String) throws(Problem) {
        let data = Data(text.utf8)
        guard !data.isEmpty else { throw Problem("Type some text or a link.") }
        // Medium correction permits more damage. Very long text is possible only with the minimum correction.
        guard data.count <= Self.mostBytes, let image = Self.image(data, correction: "M") ?? Self.image(data, correction: "L") else {
            throw Problem("Too long for a QR code. This is \(counted(data.count, "byte")), and the most that fits is \(Self.mostBytes.formatted()).")
        }
        guard let grid = Self.grid(image) else { throw Problem("The QR code could not be made.") }
        (size, modules) = grid
    }

    func isBlack(_ column: Int, _ row: Int) -> Bool { modules[row * size + column] }

    private static func image(_ data: Data, correction: String) -> CIImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = data
        filter.correctionLevel = correction
        guard let image = filter.outputImage, !image.extent.isEmpty, !image.extent.isInfinite else { return nil }
        return image
    }

    /// The filter draws one pixel for each square, with a border. This code removes the border.
    private static func grid(_ image: CIImage) -> (Int, [Bool])? {
        let width = Int(image.extent.width), height = Int(image.extent.height)
        var pixels = [UInt8](repeating: 255, count: width * height)
        let drawn = pixels.withUnsafeMutableBytes { buffer in
            guard let picture = CIContext().createCGImage(image, from: image.extent),
                  let context = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
                                          space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            context.interpolationQuality = .none
            context.draw(picture, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        let black = pixels.indices.filter { pixels[$0] < 128 }
        guard drawn, let first = black.first, let left = black.map({ $0 % width }).min(),
              let right = black.map({ $0 % width }).max() else { return nil }
        let top = first / width, size = right - left + 1
        guard size >= 21, (size - 17) % 4 == 0, top + size <= height else { return nil }
        return (size, (0..<size * size).map { pixels[(top + $0 / size) * width + left + $0 % size] < 128 })
    }

    // MARK: Files

    /// One path of rectangles. Thus the code is sharp at all sizes.
    var svg: String {
        let side = size + Self.border * 2
        var path = ""
        for row in 0..<size {
            var column = 0
            while column < size {
                guard isBlack(column, row) else { column += 1; continue }
                let start = column
                while column < size, isBlack(column, row) { column += 1 }
                path += "M\(start + Self.border) \(row + Self.border)h\(column - start)v1h-\(column - start)z"
            }
        }
        return """
            <?xml version="1.0" encoding="UTF-8"?>
            <svg xmlns="http://www.w3.org/2000/svg" width="1024" height="1024" viewBox="0 0 \(side) \(side)" shape-rendering="crispEdges">
            <rect width="\(side)" height="\(side)" fill="#fff"/>
            <path d="\(path)" fill="#000"/>
            </svg>

            """
    }

    /// Black on white, with a minimum width of `minimumSide` pixels. Each square has the same full number of pixels.
    func image(minimumSide: Int = 1024) -> CGImage? {
        let side = size + Self.border * 2
        let scale = max((minimumSide + side - 1) / side, 1)
        guard let context = CGContext(data: nil, width: side * scale, height: side * scale, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return nil }
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: side * scale, height: side * scale))
        context.setFillColor(gray: 0, alpha: 1)
        for row in 0..<size {
            for column in 0..<size where isBlack(column, row) {
                context.fill(CGRect(x: (column + Self.border) * scale, y: (side - 1 - row - Self.border) * scale, width: scale, height: scale))
            }
        }
        return context.makeImage()
    }

    enum Format: String, Sendable { case png, svg }

    func write(_ format: Format, to url: URL) throws {
        switch format {
        case .svg: try Data(svg.utf8).write(to: url)
        case .png:
            guard let image = image(),
                  let file = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
                throw Problem("The picture could not be made.")
            }
            CGImageDestinationAddImage(file, image, nil)
            guard CGImageDestinationFinalize(file) else {
                throw Problem("The picture could not be saved. Check that the disk is not full.")
            }
        }
    }
}
