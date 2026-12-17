import Core
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
import libwebp
@testable import Images

private let rasters: [UTType] = [.heic, .jpeg, .png, .webP, .tiff, .gif]

@Test(arguments: rasters, ImageFormat.allCases)
func everyFormatConverts(type: UTType, format: ImageFormat) async throws {
    let scratch = try Scratch()
    let original = try Sample.data([Sample.quarters()], type)
    let file = try scratch.file("Photo.\(type.preferredFilenameExtension!)", original)
    let outcome = try await run(file, .convert(format))
    #expect(try Data(contentsOf: file) == original)
    if type == format.type {
        #expect(outcome.reason == "Already \(format.name), so no new file was made.")
        #expect(scratch.names.count == 1)
        return
    }
    let made = try #require(outcome.file)
    #expect(made.lastPathComponent == "Photo.\(format.rawValue)")
    let opened = try Opened(made)
    #expect(opened.type == format.type.identifier)
    #expect(opened.size == PixelSize(width: 80, height: 60))
    #expect(isClose(opened.corners, Sample.corners), "\(opened.corners)")
    #expect(outcome.notes == [])
    #expect(scratch.names.count == 2)
}

@Test(arguments: [(1, 1), (101, 77), (3, 200)], ImageFormat.allCases)
func oddSizesWork(size: (Int, Int), format: ImageFormat) async throws {
    let scratch = try Scratch()
    let file = try scratch.file("a.tiff", Sample.data([Sample.quarters(size.0, size.1)], .tiff))
    #expect(try await result(file, .convert(format)).size == PixelSize(width: size.0, height: size.1))
}

@Test func existingFilesAreNeverReplaced() async throws {
    let scratch = try Scratch()
    let file = try scratch.file("a.png", Sample.data([Sample.quarters()], .png))
    let taken = try scratch.file("a.jpg", Data("mine".utf8))
    for _ in 0..<2 { try await run(file, .convert(.jpg)) }
    #expect(scratch.names == ["a 2.jpg", "a 3.jpg", "a.jpg", "a.png"])
    #expect(try Data(contentsOf: taken) == Data("mine".utf8))
}

@Test func contentDecidesNotTheName() async throws {
    let scratch = try Scratch()
    let file = try scratch.file("a.jpg", Sample.data([Sample.quarters()], .png))
    #expect(try await run(file, .convert(.png)).reason != nil)
    #expect(try await run(file, .convert(.jpg)).file?.lastPathComponent == "a 2.jpg")
}

// MARK: Orientation

/// The position of each corner of the stored image in the visible image, for orientations 1 to 8.
private let seen = [[0, 1, 2, 3], [1, 0, 3, 2], [3, 2, 1, 0], [2, 3, 0, 1], [0, 2, 1, 3], [2, 0, 3, 1], [3, 1, 2, 0], [1, 3, 0, 2]]

@Test(arguments: 1...8, [UTType.jpeg, .heic, .tiff, .png])
func orientationIsBakedInOnce(orientation: Int, type: UTType) async throws {
    let scratch = try Scratch()
    let file = try scratch.file("a.x", Sample.data([Sample.quarters()], type, properties: [kCGImagePropertyOrientation: orientation]))
    #expect(try Opened(file).orientation == orientation)
    let expected = seen[orientation - 1].map { Sample.corners[$0] }
    let size = orientation < 5 ? PixelSize(width: 80, height: 60) : PixelSize(width: 60, height: 80)
    #expect(try ImageInfo.read(file).size == size)
    for format in ImageFormat.allCases where format.type != type {
        let made = try await result(file, .convert(format))
        #expect(made.orientation == 1)
        #expect(made.size == size)
        #expect(isClose(made.corners, expected), "\(format) \(made.corners)")
    }
    let half = try await result(file, .resize(Resizing(size: .percent(50))))
    #expect(half.orientation == 1)
    #expect(half.size == PixelSize(width: size.width / 2, height: size.height / 2))
    #expect(isClose(half.corners, expected), "\(half.corners)")
}

@Test func turningKeepsEveryPixelExactly() throws {
    // A different color for each of 15 pixels.
    let image = Sample.image(5, 3) { x, y in RGBA(Float(x) / 5, Float(y) / 5, 0.5, 1) }
    let size = PixelSize(width: 5, height: 3)
    for orientation in 1...8 {
        let value = CGImagePropertyOrientation(rawValue: UInt32(orientation))!
        let upright = value.isTurned ? size.turned : size
        let turned = try ImageDrawing.draw(image, orientation: value, plan: DrawingPlan(whole: upright), source: upright, for: .png)
        #expect(turned.width == upright.width && turned.height == upright.height)
        let before = image.dataProvider!.data! as Data, after = turned.dataProvider!.data! as Data
        for y in 0..<upright.height {
            for x in 0..<upright.width {
                let (sx, sy) = switch orientation {
                case 1: (x, y); case 2: (4 - x, y); case 3: (4 - x, 2 - y); case 4: (x, 2 - y)
                case 5: (y, x); case 6: (y, 2 - x); case 7: (4 - y, 2 - x); default: (4 - y, x)
                }
                let from = sy * image.bytesPerRow + sx * 4, to = y * turned.bytesPerRow + x * 4
                #expect(before[from..<from + 3].elementsEqual(after[to..<to + 3]), "orientation \(orientation) at \(x), \(y)")
            }
        }
    }
}

// MARK: Color

@Test(arguments: ImageFormat.allCases)
func wideColorDoesNotShift(format: ImageFormat) async throws {
    let scratch = try Scratch()
    for type in [UTType.tiff, .png, .heic, .jpeg, .webP] where type != format.type {
        let file = try scratch.file("a.x", Sample.data([Sample.quarters(space: Sample.p3)], type))
        #expect(try Opened(file).profile == "Display P3", "\(type)")
        let made = try await result(file, .convert(format))
        #expect(made.profile == "Display P3")
        #expect(made.image.colorSpace?.name == CGColorSpace.displayP3)
        #expect(isClose(made.color(0.25, 0.25, in: Sample.p3), Sample.vividRed), "\(type) \(made.color(0.25, 0.25, in: Sample.p3))")
    }
    let same = try scratch.file("b.x", Sample.data([Sample.quarters(space: Sample.p3)], format.type))
    let small = try await result(same, .resize(Resizing(size: .percent(50), shape: .square)))
    #expect(small.profile == "Display P3")
    #expect(isClose(small.color(0.25, 0.25, in: Sample.p3), Sample.vividRed))
}

@Test func sixteenBitImagesKeepTheirShades() async throws {
    let scratch = try Scratch()
    // Steps that are too small for 8 bits.
    let image = Sample.image(64, 2, space: Sample.p3, bits: 16) { x, _ in RGBA(0.5 + Float(x) / 16_384, 0.25, 0.75, 1) }
    for orientation in [1, 6] {
        let file = try scratch.file("a.tiff", Sample.data([image], .tiff, properties: [kCGImagePropertyOrientation: orientation]))
        let made = try await result(file, .convert(.png))
        #expect(made.depth == 16)
        for step in stride(from: 0, to: 64, by: 9) {
            let place = (Double(step) + 0.5) / 64
            let color = orientation == 1 ? made.color(place, 0.5, in: Sample.p3) : made.color(0.5, place, in: Sample.p3)
            #expect(isClose(color, RGBA(0.5 + Float(step) / 16_384, 0.25, 0.75, 1), 0.00003), "\(color)")
        }
        for format in [ImageFormat.jpg, .webp, .heic] {
            let color = try await result(file, .convert(format)).color(0.5, 0.5, in: Sample.p3)
            #expect(isClose(color, RGBA(0.502, 0.25, 0.75, 1), 0.02), "\(format) \(color)")
        }
    }
    let large = Sample.quarters(400, 300, space: Sample.p3, bits: 16)
    let file = try scratch.file("b.png", Sample.data([large], .png))
    let made = try await result(file, .resize(Resizing(size: .longestSide(100))))
    #expect(made.depth == 16)
    #expect(made.profile == "Display P3")
    #expect(isClose(made.color(0.25, 0.25, in: Sample.p3), Sample.vividRed, 0.001))
}

@Test(arguments: [CGColorSpace.genericCMYK as String, CGColorSpace.genericGrayGamma2_2 as String, CGColorSpace.adobeRGB1998 as String])
func otherColorSpacesWork(name: String) async throws {
    let space = CGColorSpace(name: name as CFString)!
    let alpha: CGImageAlphaInfo = space.model == .rgb ? .noneSkipLast : .none
    let context = CGContext(data: nil, width: 40, height: 40, bitsPerComponent: 8, bytesPerRow: 0, space: space, bitmapInfo: alpha.rawValue)!
    context.setFillColor(CGColor(colorSpace: space, components: Array(repeating: 0.4, count: space.numberOfComponents) + [1])!)
    context.fill(CGRect(x: 0, y: 0, width: 40, height: 40))
    let scratch = try Scratch()
    let file = try scratch.file("a.tiff", Sample.data([context.makeImage()!], .tiff, properties: [kCGImagePropertyOrientation: 6]))
    let before = try Opened(file).color(0.5, 0.5)
    for format in ImageFormat.allCases {
        let after = try await result(file, .convert(format)).color(0.5, 0.5)
        #expect(isClose(before, after, 0.02), "\(format) \(before) \(after)")
    }
}

// MARK: Transparency

private let faded = Sample.image(40, 40, alpha: true) { x, _ in x < 20 ? RGBA(0, 0, 0, 0) : RGBA(1, 0, 0, 0.5) }

@Test(arguments: [UTType.png, .tiff, .webP, .heic])
func transparencyBecomesWhiteInJPG(type: UTType) async throws {
    let scratch = try Scratch()
    let file = try scratch.file("a.x", Sample.data([faded], type))
    let outcome = try await run(file, .convert(.jpg))
    #expect(outcome.notes == ["Transparent areas are now white"])
    let made = try Opened(#require(outcome.file))
    #expect(isClose(made.color(0.2, 0.5), RGBA(1, 1, 1, 1)))
    #expect(isClose(made.color(0.8, 0.5), RGBA(1, 0.5, 0.5, 1), 0.06), "\(made.color(0.8, 0.5))")
}

@Test(arguments: [ImageFormat.png, .heic, .webp])
func transparencyIsKeptElsewhere(format: ImageFormat) async throws {
    let scratch = try Scratch()
    let file = try scratch.file("a.tiff", Sample.data([faded], .tiff, properties: [kCGImagePropertyOrientation: 2]))
    let outcome = try await run(file, .convert(format))
    #expect(outcome.notes == [])
    let made = try Opened(#require(outcome.file))
    #expect(made.color(0.8, 0.5).w < 0.02)
    #expect(isClose(made.color(0.2, 0.5), RGBA(1, 0, 0, 0.5), 0.06), "\(made.color(0.2, 0.5))")
}

@Test func anUnusedAlphaChannelIsNotMentioned() async throws {
    let scratch = try Scratch()
    let file = try scratch.file("a.png", Sample.data([Sample.image(9, 9, alpha: true) { _, _ in RGBA(0, 0, 1, 1) }], .png))
    #expect(try await run(file, .convert(.jpg)).notes == [])
    // Only the last pixel is transparent.
    let last = try scratch.file("b.png", Sample.data([Sample.image(9, 9, alpha: true) { x, y in RGBA(0, 0, 1, x == 8 && y == 8 ? 0.9 : 1) }], .png))
    #expect(try await run(last, .convert(.jpg)).notes == ["Transparent areas are now white"])
}

// MARK: Several pictures in one file

private let twoFrames = [Sample.quarters(), Sample.image(80, 60) { _, _ in RGBA(0, 0, 0, 1) }]

@Test func animationsKeepTheFirstFrameAndSaySo() async throws {
    let scratch = try Scratch()
    let file = try scratch.file("a.gif", Sample.data(twoFrames, .gif))
    #expect(try ImageInfo.read(file).isAnimated)
    let outcome = try await run(file, .convert(.png))
    #expect(outcome.notes == ["First frame only"])
    #expect(isClose(try Opened(#require(outcome.file)).corners, Sample.corners))
    #expect(try await run(file, .compress(.smaller)).reason == "Animated. Left alone, because only one frame would be kept.")
    let pages = try scratch.file("b.tiff", Sample.data(twoFrames, .tiff))
    #expect(try await run(pages, .convert(.jpg)).notes == ["First page only"])
    #expect(ConvertView.note(.jpg, hasAnimation: true)?.contains("first frame") == true)
    #expect(ConvertView.note(.png, hasAnimation: false) == nil)
}

// MARK: Resize, crop and compress

@Test(arguments: [
    (Resizing(size: .longestSide(400)), 400, 300), (Resizing(size: .longestSide(9000)), 800, 600), (Resizing(size: .percent(25)), 200, 150),
    (Resizing(size: .percent(200)), 1600, 1200), (Resizing(size: .exact(PixelSize(width: 300, height: 300))), 300, 300),
    (Resizing(shape: .square), 600, 600), (Resizing(shape: .sixteenNine), 800, 450), (Resizing(size: .longestSide(160), shape: .sixteenNine), 160, 90),
    (Resizing(size: .longestSide(1), shape: .sixteenNine), 1, 1),
])
func planSizes(resizing: Resizing, width: Int, height: Int) {
    let source = PixelSize(width: 800, height: 600)
    #expect(DrawingPlan(resizing, source: source).output == PixelSize(width: width, height: height))
    if case .exact = resizing.size { return }
    // Tall images get the same shape, turned to its side.
    #expect(DrawingPlan(resizing, source: source.turned).output == PixelSize(width: height, height: width))
}

@Test func croppingKeepsTheChosenPart() async throws {
    let scratch = try Scratch()
    let file = try scratch.file("a.png", Sample.data([Sample.quarters(400, 100)], .png))
    let (red, green, blue, white) = (Sample.corners[0], Sample.corners[1], Sample.corners[2], Sample.corners[3])
    for (anchor, expected) in [(Resizing.Anchor.start, [red, red, blue, blue]), (.center, [red, green, blue, white]), (.end, [green, green, white, white])] {
        let outcome = try await run(file, .resize(Resizing(shape: .square, anchor: anchor)))
        #expect(outcome.file?.lastPathComponent.hasPrefix("a cropped") == true)
        let made = try Opened(#require(outcome.file))
        #expect(made.size == PixelSize(width: 100, height: 100))
        #expect(made.corners == expected)
        let small = try await result(file, .resize(Resizing(size: .longestSide(20), shape: .square, anchor: anchor)))
        #expect(small.size == PixelSize(width: 20, height: 20))
        #expect(isClose(small.corners, expected), "\(small.corners)")
    }
}

@Test func resizingKeepsTheFormat() async throws {
    let scratch = try Scratch()
    for (type, format) in [(UTType.jpeg, ImageFormat.jpg), (.png, .png), (.heic, .heic), (.webP, .webp), (.gif, .png), (.tiff, .png)] {
        let file = try scratch.file("a.x", Sample.data([Sample.quarters()], type))
        let outcome = try await run(file, .resize(Resizing(size: .longestSide(40))))
        #expect(outcome.file?.lastPathComponent.hasSuffix("resized.\(format.rawValue)") == true)
        #expect(outcome.notes == (type == .gif || type == .tiff ? ["Saved as PNG"] : []))
        let made = try Opened(#require(outcome.file))
        #expect(made.type == format.type.identifier)
        #expect(made.size == PixelSize(width: 40, height: 30))
        #expect(isClose(made.corners, Sample.corners))
        try FileManager.default.removeItem(at: #require(outcome.file))
    }
    let file = try scratch.file("a.x", Sample.data([Sample.quarters()], .png))
    #expect(try await run(file, .resize(Resizing(size: .longestSide(80)))).reason == "Already small enough: 80 × 60. No new file was made.")
    #expect(await message(file, .resize(Resizing(size: .exact(PixelSize(width: 30_000, height: 30_000))))) == "The new size, 30,000 × 30,000, is too large.")
    #expect(scratch.names == ["a.x"])
}

@Test(arguments: [UTType.jpeg, .heic, .webP])
func compressingMakesSmallerFiles(type: UTType) async throws {
    let scratch = try Scratch()
    let original = try Sample.data([Sample.noise(300, 200)], type, properties: [kCGImageDestinationLossyCompressionQuality: 1.0])
    let file = try scratch.file("a.x", original)
    var sizes: [Int] = []
    for level in CompressionLevel.allCases {
        let outcome = try await run(file, .compress(level))
        guard case .saved(let url, let size) = outcome.result else { Issue.record("\(outcome)"); return }
        #expect(try Data(contentsOf: url).count == size)
        #expect(outcome.originalSize == original.count)
        #expect(try Opened(url).type == type.identifier)
        sizes.append(size)
    }
    #expect(sizes == sizes.sorted() && sizes[2] < original.count)
    #expect(try Data(contentsOf: file) == original)
}

@Test func compressingNeverLeavesALargerFile() async throws {
    let scratch = try Scratch()
    let data = try Sample.data([Sample.noise(120, 90)], .jpeg, properties: [kCGImageDestinationLossyCompressionQuality: 0.05])
    let file = try scratch.file("a.jpg", data)
    #expect(try await run(file, .compress(.better)).reason == "The result was not smaller, so the original was kept.")
    #expect(scratch.names == ["a.jpg"])
    let png = try scratch.file("b.png", Sample.data([Sample.noise(120, 90)], .png))
    let once = try await run(png, .compress(.balanced))
    let twice = try await run(once.file ?? png, .compress(.balanced))
    #expect(twice.reason == "The result was not smaller, so the original was kept. WebP may be smaller.")
}

@Test func compressingPNGKeepsEveryPixel() async throws {
    let scratch = try Scratch()
    // A smooth picture with intentionally bad compression.
    let image = Sample.image(90, 90) { x, y in RGBA(Float(x) / 90, Float(y) / 90, Float(x + y) / 180, 1) }
    let file = try scratch.file("a.png", ImageWork.encode(image, as: .png, quality: 1, metadata: CGImageMetadataCreateMutable(),
                                                          pngFilter: IMAGEIO_PNG_FILTER_NONE))
    let outcome = try await run(file, .compress(.smaller))
    if let made = outcome.file {
        #expect(try Opened(made).image.dataProvider?.data as Data? == Opened(file).image.dataProvider?.data as Data?)
    } else { Issue.record("\(outcome)") }
}

@Test func webPHasASizeLimit() async throws {
    let scratch = try Scratch()
    let file = try scratch.file("a.png", Sample.data([Sample.quarters(17_000, 2)], .png))
    #expect(await message(file, .convert(.webp)) == "WebP allows at most 16,383 pixels per side. Resize it first.")
    #expect(try await result(file, .convert(.heic)).size.width == 17_000)
}

@Test(arguments: ["gif", "png", "webp"])
func firstFrameLooksRight(kind: String) async throws {
    let scratch = try Scratch()
    let data = kind == "webp" ? try animatedWebP(twoFrames) : try Sample.data(twoFrames, kind == "gif" ? .gif : .png)
    let file = try scratch.file("a.\(kind)", data)
    #expect(try ImageInfo.read(file).isAnimated)
    for format in ImageFormat.allCases where format.rawValue != kind {
        for action in [ImageRecipe.Action.convert(format), .resize(Resizing(size: .percent(50)))] {
            let outcome = try await run(file, action)
            #expect(outcome.notes.contains("First frame only"))
            let corners = try Opened(#require(outcome.file)).corners
            #expect(isClose(corners, Sample.corners), "\(action) \(corners)")
        }
    }
    #expect(try await run(file, .compress(.smaller)).file == nil)
}

func animatedWebP(_ frames: [CGImage], lossless: Int32 = 0) throws -> Data {
    let encoder = try #require(WebPAnimEncoderNew(Int32(frames[0].width), Int32(frames[0].height), nil))
    defer { WebPAnimEncoderDelete(encoder) }
    var config = WebPConfig()
    _ = WebPConfigInit(&config)
    config.lossless = lossless
    for (index, frame) in frames.enumerated() {
        var picture = WebPPicture()
        _ = WebPPictureInit(&picture)
        defer { WebPPictureFree(&picture) }
        (picture.use_argb, picture.width, picture.height) = (1, Int32(frame.width), Int32(frame.height))
        let pixels = [UInt8](frame.dataProvider!.data! as Data)
        #expect(WebPPictureImportRGBX(&picture, pixels, Int32(frame.bytesPerRow)) != 0)
        #expect(WebPAnimEncoderAdd(encoder, &picture, Int32(index * 100), &config) != 0)
    }
    _ = WebPAnimEncoderAdd(encoder, nil, Int32(frames.count * 100), nil)
    var output = WebPData()
    defer { WebPDataClear(&output) }
    #expect(WebPAnimEncoderAssemble(encoder, &output) != 0)
    return Data(bytes: output.bytes, count: output.size)
}

// MARK: HDR

@Test func lostHDRIsMentioned() async throws {
    let scratch = try Scratch()
    let hlg = CGColorSpace(name: CGColorSpace.itur_2100_HLG)!
    let flat = try scratch.file("a.heic", Sample.data([Sample.quarters(space: hlg, bits: 16)], .heic))
    let outcome = try await run(flat, .convert(.jpg))
    #expect(outcome.notes == ["HDR brightness was not kept"])
    let made = try Opened(#require(outcome.file))
    #expect(made.profile == "Display P3")
    #expect(made.color(0.25, 0.25).x > 0.9 && made.color(0.25, 0.25).z < 0.3, "\(made.corners)")
}
