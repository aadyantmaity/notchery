import Core
import Foundation
import ImageIO
import Testing
@testable import Images

struct CropBoxTests {
    private let size = PixelSize(width: 400, height: 300)

    private func drag(_ box: inout CropBox, _ edges: CropBox.Edges, _ x: CGFloat, _ y: CGFloat) {
        box.resize(from: box.rect, edges, by: CGSize(width: x, height: y), minimum: 20)
    }

    @Test func edgesAndCornersMoveOnlyTheirSides() {
        var box = CropBox(image: size)
        #expect(box.isWhole)
        drag(&box, .left, 50, 99)
        #expect(box.rect == CGRect(x: 50, y: 0, width: 350, height: 300))
        drag(&box, [.right, .bottom], -100, -60)
        #expect(box.rect == CGRect(x: 50, y: 0, width: 250, height: 240))
        drag(&box, .top, 0, 40)
        #expect(box.rect == CGRect(x: 50, y: 40, width: 250, height: 200))
        #expect(!box.isWhole)
    }

    @Test func staysInTheImageAndKeepsASmallestSize() {
        for shape in Resizing.Shape.allCases {
            for edges in CropBox.Edges.all {
                for (x, y) in [(900, 900), (-900, -900), (900, -900), (-900, 900), (13, -7)] as [(CGFloat, CGFloat)] {
                    var box = CropBox(image: size)
                    box.setShape(shape)
                    box.resize(from: box.rect, [.left, .top], by: CGSize(width: 80, height: 60), minimum: 20)
                    drag(&box, edges, x, y)
                    let whole = CGRect(x: 0, y: 0, width: 400, height: 300)
                    #expect(whole.insetBy(dx: -0.001, dy: -0.001).contains(box.rect), "\(shape) \(edges) \(box.rect)")
                    #expect(box.rect.width >= 19.99 && box.rect.height >= 19.99, "\(shape) \(edges) \(box.rect)")
                    if let ratio = box.ratio { #expect(abs(box.rect.width / box.rect.height - ratio) < 0.001, "\(shape) \(edges)") }
                    #expect(whole.contains(box.pixels))
                }
            }
        }
    }

    @Test func aFixedShapeKeepsTheOppositeCorner() {
        var box = CropBox(image: size)
        box.setShape(.square)
        #expect(box.rect == CGRect(x: 50, y: 0, width: 300, height: 300))
        drag(&box, [.left, .top], 100, 100)
        #expect(box.rect == CGRect(x: 150, y: 100, width: 200, height: 200))
    }

    @Test func movesWithoutAChangeOfSize() {
        var box = CropBox(image: size)
        drag(&box, [.right, .bottom], -200, -200)
        box.move(from: box.rect, by: CGSize(width: 60, height: 30))
        #expect(box.rect == CGRect(x: 60, y: 30, width: 200, height: 100))
        box.move(from: box.rect, by: CGSize(width: 900, height: -900))
        #expect(box.rect == CGRect(x: 200, y: 0, width: 200, height: 100))
    }

    @Test func aTallImageGetsATallShape() {
        var box = CropBox(image: PixelSize(width: 300, height: 400))
        box.setShape(.fourThree)
        #expect(box.isWhole)
        box.setShape(.sixteenNine)
        #expect(box.rect.width == 225 && box.rect.height == 400)
    }

    @Test func verySmallImagesWork() {
        var box = CropBox(image: PixelSize(width: 1, height: 1))
        drag(&box, [.left, .top], 5, 5)
        #expect(box.pixels == CGRect(x: 0, y: 0, width: 1, height: 1))
    }
}

/// The colors are red, green, blue and white, from the top left. The file has 80 × 60 pixels.
@Test(arguments: [UInt32](1...8)) func cropUsesThePictureThatTheUserSees(orientation: UInt32) async throws {
    let scratch = try Scratch()
    let file = try scratch.file("a.png", Sample.data([Sample.quarters()], .png, properties: [kCGImagePropertyOrientation: orientation]))
    let preview = try await CropPreview.load(file)
    let size = preview.info.size
    #expect(preview.image.width == size.width && preview.image.height == size.height)
    // The bottom right quarter of the upright picture.
    let part = CGRect(x: size.width / 2, y: size.height / 2, width: size.width / 2, height: size.height / 2)
    let outcome = try await run(file, .crop(part))
    let made = try #require(outcome.file)
    #expect(made.lastPathComponent == "a cropped.png")
    let after = try await CropPreview.load(made)
    #expect(after.info.size == PixelSize(width: size.width / 2, height: size.height / 2))
    func color(_ image: CGImage, _ x: Int, _ y: Int) throws -> [UInt8] {
        let context = try #require(CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: Sample.sRGB, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.draw(try #require(image.cropping(to: CGRect(x: x, y: y, width: 1, height: 1))), in: CGRect(x: 0, y: 0, width: 1, height: 1))
        return (0..<3).map { context.data!.load(fromByteOffset: $0, as: UInt8.self) }
    }
    let wanted = try color(preview.image, size.width * 3 / 4, size.height * 3 / 4)
    for (x, y) in [(2, 2), (after.image.width - 3, 2), (2, after.image.height - 3), (after.image.width - 3, after.image.height - 3)] {
        #expect(try color(after.image, x, y) == wanted)
    }
}

@Test func cropOfTheWholeImageMakesNoFile() async throws {
    let scratch = try Scratch()
    let file = try scratch.file("a.png", Sample.data([Sample.quarters()], .png))
    #expect(try await run(file, .crop(CGRect(x: 0, y: 0, width: 80, height: 60))).file == nil)
    await #expect(throws: (any Error).self) { try await run(file, .crop(CGRect(x: 500, y: 0, width: 80, height: 60))) }
    #expect(scratch.names == ["a.png"])
}
