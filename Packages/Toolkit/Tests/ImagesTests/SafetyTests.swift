import Core
import Foundation
import ImageIO
import Network
import SwiftUI
import Synchronization
import Testing
import UniformTypeIdentifiers
import zlib
@testable import Images

// MARK: Bad files

@Test func badFilesSayWhatIsWrong() async throws {
    let scratch = try Scratch()
    #expect(await message(try scratch.file("a.jpg", Data("hello".utf8))) == "Not an image. Choose another file.")
    #expect(await message(try scratch.file("b.jpg", Data())) == "This file is empty.")
    #expect(await message(scratch.url) == "This is a folder. Choose the images inside it.")
    #expect(await message(scratch.url.appending(path: "gone.png")) == "This file could not be found or opened.")
    #expect(await message(try scratch.file("c.svg", Data("<svg><rect".utf8))) == "This SVG could not be read. It may be damaged.")
    #expect(await message(try scratch.file("d.bmp", Sample.data([Sample.quarters()], .bmp))).contains("is not supported"))
    #expect(scratch.names.count == 4)
}

@Test(arguments: [UTType.jpeg, .png, .heic, .webP, .tiff, .gif])
func filesCutShortAreRefused(type: UTType) async throws {
    let scratch = try Scratch()
    let data = try Sample.data([Sample.noise(200, 200)], type)
    for share in [0.5, 0.95] {
        let file = try scratch.file("a.x", data.prefix(Int(Double(data.count) * share)))
        for action in [ImageRecipe.Action.convert(type == .png ? .jpg : .png), .resize(Resizing(size: .percent(20)))] {
            let text = await message(file, action)
            #expect(text.hasPrefix("This image is damaged") || text == Problem.notAnImage.message, "\(share) \(text)")
        }
    }
    #expect(scratch.names == ["a.x"])
}

/// A valid black PNG of `side` by `side` pixels, with one bit for each pixel. It uses 200 KB on the disk and
/// gigabytes in memory.
private func bomb(_ side: Int) -> Data {
    func bytes(_ value: Int) -> [UInt8] { (0..<4).map { UInt8(truncatingIfNeeded: value >> (24 - 8 * $0)) } }
    func chunk(_ name: String, _ body: [UInt8]) -> [UInt8] {
        let content = Array(name.utf8) + body
        return bytes(body.count) + content + bytes(Int(crc32(0, content, UInt32(content.count))))
    }
    let rows = [UInt8](repeating: 0, count: side * (side / 8 + 1))
    var size = compressBound(UInt(rows.count))
    var packed = [UInt8](repeating: 0, count: Int(size))
    compress2(&packed, &size, rows, UInt(rows.count), 1)
    return Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A] + chunk("IHDR", bytes(side) + bytes(side) + [1, 0, 0, 0, 0])
        + chunk("IDAT", Array(packed.prefix(Int(size)))) + chunk("IEND", []))
}

@Test func decompressionBombsAreRefused() async throws {
    let scratch = try Scratch()
    // A small image, to show that the file is correct.
    #expect(try await result(scratch.file("ok.png", bomb(800)), .convert(.jpg)).size == PixelSize(width: 800, height: 800))
    let file = try scratch.file("a.png", bomb(32_000))
    #expect(try Data(contentsOf: file).count < 1_000_000)
    let start = ContinuousClock.now
    for action in [ImageRecipe.Action.convert(.jpg), .compress(.smaller), .resize(Resizing(size: .longestSide(10)))] {
        let text = await message(file, action)
        #expect(text == "Too large to open safely: 32,000 × 32,000 pixels.")
    }
    #expect(ContinuousClock.now - start < .seconds(2))
    #expect(ImageInfo.memory(PixelSize(width: .max, height: 2), bitsPerComponent: 8) == .max)
}

@Test func readOnlyFoldersAreExplained() async throws {
    let scratch = try Scratch()
    let file = try scratch.file("a.png", Sample.data([Sample.quarters()], .png))
    try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: scratch.url.path)
    let text = await message(file, .convert(.jpg))
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: scratch.url.path)
    #expect(text == "This folder is read-only. Choose another folder to save in.")
}

// MARK: SVG

private func svg(_ body: String) throws -> SVGFile { try SVGFile(data: Sample.svg(body)) }

@Test func svgIsDrawnSharpAndClear() async throws {
    let scratch = try Scratch()
    let file = try scratch.file("a.svg", Sample.svg("<rect width='50' height='50' fill='#f00'/>"))
    let outcome = try await run(file, .convert(.png))
    #expect(outcome.notes == ["Drawn at 1,024 × 512"])
    let made = try Opened(#require(outcome.file))
    #expect(made.size == PixelSize(width: 1024, height: 512))
    #expect(isClose(made.color(0.25, 0.5), RGBA(1, 0, 0, 1)) && made.color(0.75, 0.5).w == 0)
    // If the app enlarged a small picture, the edge would not be sharp.
    #expect(made.color(511.0 / 1024, 0.5).w == 1 && made.color(512.0 / 1024, 0.5).w == 0)
    #expect(try await run(file, .convert(.jpg)).notes == ["Drawn at 1,024 × 512", "Transparent areas are now white"])
    #expect(try await result(file, .resize(Resizing(size: .longestSide(3000)))).size == PixelSize(width: 3000, height: 1500))
    #expect(try await result(file, .resize(Resizing(size: .longestSide(64)))).size == PixelSize(width: 64, height: 32))
    #expect(try await result(file, .resize(Resizing(size: .exact(PixelSize(width: 90, height: 90))))).size == PixelSize(width: 90, height: 90))
    #expect(await message(file, .compress(.smaller)) == "An SVG has no pixels to compress. Convert it to PNG or WebP.")
}

@Test func svgSizesStayReasonable() throws {
    #expect(try SVGFile(data: Sample.svg("<rect/>", size: "width='1e9' height='1e9'")).defaultSize == PixelSize(width: 4096, height: 4096))
    #expect(try SVGFile(data: Sample.svg("<rect/>", size: "width='1e7' height='1'")).defaultSize == PixelSize(width: 4096, height: 1))
    #expect(try SVGFile(data: Sample.svg("<rect/>", size: "viewBox='0 0 1500 750'")).defaultSize == PixelSize(width: 3000, height: 1500))
}

@Test func svgLoadsNothing() async throws {
    let scratch = try Scratch()
    // Solid blue, which must never show.
    let secret = try scratch.file("secret.png", Sample.data([Sample.image(20, 20) { _, _ in RGBA(0, 0, 1, 1) }], .png))
    let listener = try NWListener(using: .tcp, on: .any)
    let connections = Mutex(0)
    listener.newConnectionHandler = { connection in
        connections.withLock { $0 += 1 }
        connection.cancel()
    }
    await withCheckedContinuation { continuation in
        listener.stateUpdateHandler = { if case .ready = $0 { continuation.resume() } }
        listener.start(queue: .global())
    }
    defer { listener.cancel() }
    let server = "http://127.0.0.1:\(try #require(listener.port).rawValue)"
    let links = [secret.absoluteString, secret.path, "secret.png", "\(server)/a.png"]
    for link in links {
        for body in ["<image width='100' height='50' href='\(link)'/>", "<image width='100' height='50' xlink:href='\(link)'/>",
                     "<use href='\(link)#a'/>", "<filter id='f'><feImage href='\(link)'/></filter><rect width='100' height='50' fill='none' filter='url(#f)'/>"] {
            let file = try scratch.file("a.svg", Sample.svg(body))
            let outcome = try await run(file, .convert(.png))
            #expect(outcome.notes.contains("Linked pictures were not loaded"))
            let made = try Opened(#require(outcome.file))
            for x in stride(from: 0.05, to: 1, by: 0.1) { #expect(!isClose(made.color(x, 0.5), RGBA(0, 0, 1, 1), 0.2)) }
        }
        let quiet = "<style>@import url('\(link)'); @font-face { font-family: x; src: url('\(link)') } text { font-family: x }</style>"
            + "<text y='20' fill='url(\(link)#a)'>hi</text>"
        try await run(try scratch.file("b.svg", Sample.svg(quiet)), .convert(.png))
        let entity = "<!DOCTYPE svg SYSTEM '\(link)' [<!ENTITY x SYSTEM '\(link)'>]>" + String(decoding: Sample.svg("<text y='20'>&x;</text>"), as: UTF8.self)
        _ = await message(try scratch.file("c.svg", Data(entity.utf8)))
    }
    try await Task.sleep(for: .milliseconds(300))
    #expect(connections.withLock { $0 } == 0)
    // Pictures in the file are permitted.
    let inside = "<image width='100' height='50' preserveAspectRatio='none' href='data:image/png;base64,\(try Data(contentsOf: secret).base64EncodedString())'/>"
    let outcome = try await run(try scratch.file("d.svg", Sample.svg(inside)), .convert(.png))
    #expect(!outcome.notes.contains("Linked pictures were not loaded"))
    #expect(isClose(try Opened(#require(outcome.file)).color(0.5, 0.5), RGBA(0, 0, 1, 1)))
}

@Test(arguments: [
    "<g id='a'><use href='#b'/></g><g id='b'><use xlink:href='#a'/></g>",
    "<g id='a'><use href='#a'/></g>",
    "<pattern id='p' width='1' height='1'><rect width='9' height='9' fill='url(#p)'/></pattern><rect width='9' height='9' fill='url(#p)'/>",
    "<style>.c, .d { fill: url('#p') }</style><pattern id='p' width='1' height='1'><rect class='d' width='9' height='9'/></pattern><rect class='c' width='9' height='9'/>",
    "<mask id='m'><rect width='9' height='9' style='mask: url(#m)'/></mask><rect width='9' height='9' mask='url(#m)'/>",
])
func circularSVGsAreRefused(body: String) {
    // AppKit crashes on the first of these.
    #expect(throws: Problem("This SVG refers to itself in a circle, so it cannot be drawn.")) { try svg(body) }
}

@Test func explodingSVGsAreRefused() {
    let tooComplex = Problem("This SVG is too complex to draw safely.")
    var copies = "<defs><rect id='a0' width='1' height='1'/>"
    for level in 1...9 { copies += "<g id='a\(level)'>" + String(repeating: "<use href='#a\(level - 1)'/><use href='#a\(level - 1)' x='1'/>", count: 5) + "</g>" }
    #expect(throws: tooComplex) { try svg(copies + "</defs><use href='#a9'/>") }
    #expect(throws: tooComplex) { try svg(String(repeating: "<g>", count: 150) + String(repeating: "</g>", count: 150)) }
    for order in [Array(1...3000), (1...3000).reversed()] {
        let chain = order.map { "<g id='c\($0)'><use href='#c\($0 - 1)'/></g>" }.joined()
        #expect(throws: tooComplex) { try svg(chain) }
    }
    let entities = "<!DOCTYPE svg [<!ENTITY a 'lol'><!ENTITY b '&a;&a;&a;&a;&a;'>]>"
    #expect(throws: tooComplex) { try SVGFile(data: Data(entities.utf8) + Sample.svg("<text>&b;</text>")) }
    #expect(throws: tooComplex) { try SVGFile(data: Data("<!DOCTYPE svg [<!ENTITY a '<rect/>'>]>".utf8) + Sample.svg("&a;")) }
}

@Test func ordinarySVGsPassTheCheck() throws {
    // The format of drawing apps: namespaces as entities, class styles for gradients, and shared parts.
    let start = "<?xml version='1.0'?><!DOCTYPE svg PUBLIC '-//W3C//DTD SVG 1.1//EN' 'http://www.w3.org/Graphics/SVG/1.1/DTD/svg11.dtd' [<!ENTITY ns_x 'http://example.com/x'>]>"
    let body = """
        <style>.cls-1 { fill: url(#g); } .cls-2 { mask: url(#m); clip-path: url(#c) }</style>
        <defs><linearGradient id='g0'><stop offset='0' class='cls-1' stop-color='red'/></linearGradient><linearGradient id='g' xlink:href='#g0'/>
        <mask id='m'><rect class='cls-1' width='50' height='50'/></mask><clipPath id='c'><rect width='50' height='50'/></clipPath></defs>
        <g class='cls-2'><rect class='cls-1' width='50' height='50'/></g><a href='https://example.com'><use href='#m'/></a>
        """
    let file = try SVGFile(data: Data(start.utf8) + Sample.svg(body))
    #expect(!file.hasMissingLinks)
    #expect(try file.draw(PixelSize(width: 100, height: 50)).width == 100)
    // The maximum permitted depth, on the small stack of a background thread.
    let deep = String(repeating: "<g>", count: 90) + "<rect width='9' height='9'/>" + String(repeating: "</g>", count: 90)
    #expect(try svg(deep).draw(PixelSize(width: 10, height: 5)).width == 10)
}

// MARK: Turns

@Test func theGateLimitsAndKeepsOrder() async throws {
    let gate = Gate(places: 2)
    let running = Mutex((now: 0, most: 0))
    try await withThrowingTaskGroup { group in
        for index in 0..<40 {
            group.addTask {
                let places = index % 5 == 0 ? 2 : 1
                try await gate.enter(places)
                defer { gate.leave(places) }
                running.withLock { $0.now += places; $0.most = max($0.most, $0.now) }
                try await Task.sleep(for: .milliseconds(1))
                running.withLock { $0.now -= places }
            }
        }
        try await group.waitForAll()
    }
    #expect(running.withLock { $0.most } == 2)
}

@Test func waitingCanBeCancelled() async throws {
    let gate = Gate(places: 1)
    try await gate.enter(1)
    let waiting = Task { try await gate.enter(1) }
    let next = Task { try await gate.enter(5) }
    try await Task.sleep(for: .milliseconds(20))
    waiting.cancel()
    await #expect(throws: CancellationError.self) { try await waiting.value }
    gate.leave(1)
    try await next.value
    gate.leave(5)
    try await gate.enter(1)
}

@Test func cancellingLeavesNothingBehind() async throws {
    let scratch = try Scratch()
    let file = try scratch.file("a.png", Sample.data([Sample.noise(1500, 1500)], .png))
    for format in [ImageFormat.webp, .jpg, .heic] {
        // Cancels from inside, after the work started.
        let task = Task<ImageOutcome, any Error> {
            let context = FileJobContext { if $0 >= 0.4 { withUnsafeCurrentTask { $0?.cancel() } } }
            return try await ImageWork.run(file, ImageRecipe(action: .convert(format)), context)
        }
        await #expect(throws: CancellationError.self) { try await task.value }
    }
    #expect(scratch.names == ["a.png"])
}

@Test func webPReportsProgress() throws {
    var steps: [Double] = []
    _ = try WebPWriter.encode(Sample.noise(400, 400), quality: 0.9, metadata: CGImageMetadataCreateMutable()) { steps.append($0); return true }
    #expect(steps.count > 3 && steps == steps.sorted() && steps.last ?? 0 > 0.9, "\(steps)")
    #expect(throws: CancellationError.self) {
        try WebPWriter.encode(Sample.noise(400, 400), quality: 0.9, metadata: CGImageMetadataCreateMutable()) { _ in false }
    }
}

// MARK: Batches

@MainActor private func finish(_ batch: ImageBatch) async throws {
    let deadline = ContinuousClock.now + .seconds(60)
    while batch.isRunning, .now < deadline { try await Task.sleep(for: .milliseconds(10)) }
    #expect(!batch.isRunning)
}

@MainActor @Test func oneBadFileDoesNotStopTheRest() async throws {
    let scratch = try Scratch()
    let good = try (1...4).map { try scratch.file("\($0).png", Sample.data([Sample.quarters()], .png)) }
    let bad = try scratch.file("bad.png", Sample.data([Sample.noise(99, 99)], .png).prefix(9000))
    let batch = ImageBatch()
    batch.load([good[0], bad] + good[1...] + [good[0]])
    batch.load(good)
    #expect(batch.items.count == 5)
    let recipe = ImageRecipe(action: .convert(.jpg))
    batch.start(recipe)
    #expect(batch.isRunning && batch.pending(recipe).isEmpty)
    try await finish(batch)
    #expect(batch.items.map(\.line.state) == [.done, .failed, .done, .done, .done])
    #expect(batch.items[1].line.detail == Problem.damaged.message)
    #expect(batch.items[0].line.name == "1.jpg" && batch.items[0].line.action == .show)
    #expect(scratch.names.count { $0.hasSuffix(".jpg") } == 4)
    // There is no more work until the settings change.
    #expect(batch.pending(recipe).isEmpty)
    #expect(batch.pending(ImageRecipe(action: .convert(.webp))).count == 5)
}

@MainActor @Test func cancelWorksPerFile() async throws {
    let scratch = try Scratch()
    let files = try (1...5).map { try scratch.file("\($0).png", Sample.data([Sample.noise(900, 900)], .png)) }
    let batch = ImageBatch()
    batch.add(files)
    let recipe = ImageRecipe(action: .convert(.webp))
    batch.start(recipe)
    batch.items[4].act(.cancel, in: batch)
    try await finish(batch)
    #expect(batch.items.map(\.line.state) == [.done, .done, .done, .done, .waiting])
    #expect(batch.items[4].line.detail == "Cancelled")
    #expect(batch.pending(recipe).count == 1)
    #expect(scratch.names.count == 9)
    batch.items[4].act(.remove, in: batch)
    #expect(batch.items.count == 4)
}

@MainActor @Test func filesAreCheckedBeforeStarting() async throws {
    let scratch = try Scratch()
    let item = ImageItem(try scratch.file("a.txt", Data("hi".utf8)))
    #expect(item.line.detail == "Reading")
    item.show(await item.read())
    #expect(item.line == ImageLine(name: "a.txt", info: nil, problem: "Not an image. Choose another file.", job: .idle, outcome: nil, verb: ""))
    #expect(item.line.state == .failed && item.line.action == .remove)
    #expect(!item.needs(ImageRecipe(action: .convert(.jpg))))
}

@Test func rowsReadLikeTheDesign() {
    var info = ImageInfo(kind: .raster(.gif), storedSize: PixelSize(width: 4032, height: 3024), orientation: .right, frames: 3)
    info.fileSize = 3_400_000
    info.hasLocation = true
    func line(_ job: FileJob.State, _ outcome: ImageOutcome? = nil) -> ImageLine {
        ImageLine(name: "a.gif", info: info, problem: nil, job: job, outcome: outcome, verb: "Converting")
    }
    #expect(line(.idle).detail == "3.4 MB, 3,024 × 4,032, animated, has location")
    #expect(line(.running(progress: 0)).detail == "Waiting" && line(.running(progress: 0)).state == .waiting)
    #expect(line(.running(progress: 0.63)).detail == "Converting, 63%" && line(.running(progress: 0.63)).action == .cancel)
    let made = URL(filePath: "/tmp/a.jpg")
    let done = line(.finished([made]), ImageOutcome(result: .saved(made, size: 2_100_000), originalSize: 3_400_000))
    #expect(done.detail == "2.1 MB, was 3.4 MB" && done.name == "a.jpg" && done.state == .done && done.action == .show)
    let noted = line(.finished([made]), ImageOutcome(result: .saved(made, size: 2_100_000), originalSize: 3_400_000, notes: ["First frame only"]))
    #expect(noted.detail == "2.1 MB, was 3.4 MB. First frame only")
    #expect(line(.finished([]), ImageOutcome(result: .kept("Why."), originalSize: 1)).detail == "Why.")
}

// MARK: Suggestions and layout

@Test func onlyImagesAreSuggested() {
    func scores(_ input: ToolInput) -> [Double] { ImagesModule.tools.map { $0.match(input) } }
    func files(_ names: String...) -> ToolInput { .files(names.map { URL(filePath: "/nowhere/\($0)") }) }
    #expect(scores(files("a.HEIC", "b.jpg", "c.svg")) == [0.95, 0.9, 0, 0.85], "the crop tool uses one image")
    #expect(scores(files("a.jpg")) == [0.95, 0.9, 0.88, 0.85])
    #expect(scores(files("a.png", "b.pdf")) == [0.6, 0.55, 0, 0.5])
    for input in [files("a.pdf"), files("png"), files(), .text("photo.png"), .none] { #expect(scores(input) == [0, 0, 0, 0]) }
    #expect(ToolRegistry(tools: ImagesModule.tools).suggestions(for: files("a.webp")).first?.id == "image-converter")
    let many = ToolInput.files((0..<20_000).map { URL(filePath: "/nowhere/\($0).png") })
    #expect(ContinuousClock().measure { _ = scores(many) } < .seconds(1))
}

/// The content of a tool gets 336 points of the panel.
@MainActor @Test func toolsFitThePanel() async throws {
    let scratch = try Scratch()
    let paths = ToolkitPaths(support: scratch.url)
    let context = ToolkitContext(paths: paths)
    let batch = ImageBatch()
    batch.add((0..<1234).map { scratch.url.appending(path: "A rather long name for a photo \($0).jpeg") })
    var views: [(String, AnyView)] = ImagesModule.tools.map { ($0.name, $0.makeView(.none)) }
    for batch in [ImageBatch(), batch] {
        views += [("convert", AnyView(ConvertView(files: [], batch: batch))), ("compress", AnyView(CompressView(files: [], batch: batch)))]
        for mode in ResizeView.Mode.allCases {
            for shape in [Resizing.Shape.original, .sixteenNine] {
                views.append(("\(mode) \(shape)", AnyView(ResizeView(files: [], batch: batch, mode: mode, shape: shape))))
            }
        }
    }
    for (name, view) in views {
        let size = NSHostingController(rootView: view.environment(context)).sizeThatFits(in: CGSize(width: 336, height: 100_000))
        #expect(size.width <= 336 && size.height > 80, "\(name) \(size)")
    }
}

/// A title becomes shorter when there is no space. Thus a cut title does not show as a page that is too wide.
@MainActor @Test func titlesAreNotCutOff() {
    func width(_ title: String, _ controls: some View) -> CGFloat {
        NSHostingView(rootView: ToolPage(title) { EmptyView() } controls: { controls }.fixedSize()).fittingSize.width
    }
    #expect(width("Image converter", ConvertView.choice(.constant(.jpg))) <= 336)
    #expect(width("Compress", CompressView.choice(.constant(.smaller))) <= 336)
    for mode in ResizeView.Mode.allCases { #expect(width("Resize images", ResizeView(files: [], mode: mode).fields) <= 336, "\(mode)") }
}

/// The results show in groups, and no image can be missing at the end.
@MainActor @Test func aLongListGetsAllItsResults() async throws {
    let scratch = try Scratch()
    let data = try Sample.data([Sample.quarters(8, 8)], .png)
    let files = try (0..<300).map { try scratch.file("\($0).png", $0 % 50 == 7 ? Data("no".utf8) : data) }
    let batch = ImageBatch()
    batch.add(files)
    for _ in 0..<1_000 where batch.items.contains(where: { $0.info == nil && $0.problem == nil }) { try await Task.sleep(for: .milliseconds(10)) }
    #expect(batch.items.count { $0.info != nil } == 294 && batch.items.count { $0.problem != nil } == 6)
}

/// The tool tries some methods at the same time. None of their files can stay.
@Test func compressedPNGLeavesOneFile() async throws {
    let scratch = try Scratch()
    let file = try scratch.file("a.png", Sample.data([Sample.quarters(600, 400)], .png))
    let outcome = try await run(file, .compress(.smaller))
    let names = try FileManager.default.contentsOfDirectory(atPath: scratch.url.path).sorted()
    #expect(names == (outcome.file == nil ? ["a.png"] : ["a compressed.png", "a.png"]))
}
