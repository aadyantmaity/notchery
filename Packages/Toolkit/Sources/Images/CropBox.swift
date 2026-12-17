import CoreGraphics

/// The part of an image to keep, in pixels from the top left corner of the upright image.
struct CropBox: Equatable, Sendable {
    /// The edges that a drag moves. A corner is two edges.
    struct Edges: OptionSet, Hashable, Sendable {
        let rawValue: Int
        static let left = Edges(rawValue: 1), right = Edges(rawValue: 2), top = Edges(rawValue: 4), bottom = Edges(rawValue: 8)
        static let all: [Edges] = [.left, .right, .top, .bottom, [.left, .top], [.right, .top], [.left, .bottom], [.right, .bottom]]
        var isCorner: Bool { rawValue.nonzeroBitCount == 2 }
        var isHorizontal: Bool { self == .left || self == .right }
    }

    let image: CGSize
    private(set) var rect: CGRect
    /// The width divided by the height, or nil if the user can select all shapes.
    private(set) var ratio: CGFloat?

    init(image: PixelSize) {
        self.image = CGSize(width: image.width, height: image.height)
        rect = CGRect(origin: .zero, size: self.image)
    }

    /// In full pixels, and always in the image.
    var pixels: CGRect {
        let minX = min(max(rect.minX.rounded(), 0), image.width - 1), minY = min(max(rect.minY.rounded(), 0), image.height - 1)
        return CGRect(x: minX, y: minY, width: max(min(rect.maxX.rounded(), image.width) - minX, 1),
                      height: max(min(rect.maxY.rounded(), image.height) - minY, 1))
    }

    var isWhole: Bool { pixels.size == image }

    /// A tall image gets a tall shape, thus 4:3 becomes 3:4. The box gets the largest size that fits.
    mutating func setShape(_ shape: Resizing.Shape) {
        guard let value = shape.ratio else { ratio = nil; return }
        let ratio = image.height > image.width ? 1 / value : value
        self.ratio = ratio
        let width = min(image.width, image.height * ratio)
        rect = CGRect(x: (image.width - width) / 2, y: (image.height - width / ratio) / 2, width: width, height: width / ratio)
    }

    mutating func reset() {
        ratio = nil
        rect = CGRect(origin: .zero, size: image)
    }

    /// Moves the full box. `start` is the box at the start of the drag.
    mutating func move(from start: CGRect, by drag: CGSize) {
        rect.origin = CGPoint(x: min(max(start.minX + drag.width, 0), image.width - start.width),
                              y: min(max(start.minY + drag.height, 0), image.height - start.height))
    }

    /// Moves one or two edges. The opposite edge or corner stays in its position.
    mutating func resize(from start: CGRect, _ edges: Edges, by drag: CGSize, minimum: CGFloat) {
        let least = min(minimum, start.width, start.height)
        guard let ratio else {
            var (left, right, top, bottom) = (start.minX, start.maxX, start.minY, start.maxY)
            if edges.contains(.left) { left = min(max(left + drag.width, 0), right - least) }
            if edges.contains(.right) { right = max(min(right + drag.width, image.width), left + least) }
            if edges.contains(.top) { top = min(max(top + drag.height, 0), bottom - least) }
            if edges.contains(.bottom) { bottom = max(min(bottom + drag.height, image.height), top + least) }
            rect = CGRect(x: left, y: top, width: right - left, height: bottom - top)
            return
        }
        let wide = start.width + (edges.contains(.left) ? -drag.width : drag.width)
        let high = start.height + (edges.contains(.top) ? -drag.height : drag.height)
        // The space from the edge that stays to the side of the image.
        var spaceX = edges.contains(.left) ? start.maxX : image.width - start.minX
        var spaceY = edges.contains(.top) ? start.maxY : image.height - start.minY
        let wanted: CGFloat
        if edges.isCorner {
            wanted = max(wide, high * ratio)
        } else if edges.isHorizontal {
            wanted = wide
            spaceY = 2 * min(start.midY, image.height - start.midY)
        } else {
            wanted = high * ratio
            spaceX = 2 * min(start.midX, image.width - start.midX)
        }
        let most = min(spaceX, spaceY * ratio)
        let width = min(max(wanted, least * max(ratio, 1)), most), height = width / ratio
        let x = edges.contains(.left) ? start.maxX - width : edges.contains(.right) ? start.minX : start.midX - width / 2
        let y = edges.contains(.top) ? start.maxY - height : edges.contains(.bottom) ? start.minY : start.midY - height / 2
        rect = CGRect(x: x, y: y, width: width, height: height)
    }
}
