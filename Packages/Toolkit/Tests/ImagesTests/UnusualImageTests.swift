import Core
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import Images

// Rare and malicious images. Each test protects the correction of an earlier error.

/// Stops the process if it uses more than `seconds` or 1.5 GB. Use it only in an exit test.
private func guardProcess(seconds: Double) {
    let end = Date.now + seconds
    Thread.detachNewThread {
        while true {
            usleep(10_000)
            var info = rusage_info_v4()
            _ = withUnsafeMutablePointer(to: &info) {
                $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(getpid(), RUSAGE_INFO_V4, $0) }
            }
            if info.ri_phys_footprint > 1500 << 20 || .now > end { _exit(9) }
        }
    }
}

/// The check reads only the outer SVG. AppKit also draws the SVG in the data link, and crashes. The crash occurs when
/// the user adds the file to the tool, before a click.
@Test func circularSVGInADataLink() async {
    await #expect(processExitsWith: .success) {
        let inner = Sample.svg("<g id='a'><use href='#b'/></g><g id='b'><use href='#a'/></g>").base64EncodedString()
        let scratch = try Scratch()
        let file = try scratch.file("a.svg", Sample.svg("<image width='100' height='50' href='data:image/svg+xml;base64,\(inner)'/>"))
        _ = try? ImageInfo.read(file)
    }
}

/// 300 bytes that use more than 3 GB.
@Test func hugeSVGFilter() async {
    await #expect(processExitsWith: .success) {
        guardProcess(seconds: 30)
        let scratch = try Scratch()
        let body = "<filter id='f' x='-1000%' y='-1000%' width='99999%' height='99999%'><feGaussianBlur stdDeviation='999'/></filter>"
            + "<rect width='100' height='50' filter='url(#f)'/>"
        let file = try scratch.file("a.svg", Sample.svg(body))
        _ = try? await run(file, .convert(.png))
    }
}

/// 8,000 masks need approximately two minutes, and a cancel cannot stop the drawing. Thus the app refuses the file.
@Test func manyMasksAreRefusedAndUsualOnesAreNot() async throws {
    func file(_ count: Int) -> Data {
        Sample.svg("<mask id='m'><rect width='100' height='50' fill='white'/></mask>"
            + String(repeating: "<g mask='url(#m)' opacity='.9'><rect width='100' height='50'/></g>", count: count))
    }
    let slow = try SVGFile(data: file(8_000)), usual = try SVGFile(data: file(100))
    #expect(throws: Problem.self) { try slow.draw(slow.defaultSize) }
    _ = try usual.draw(usual.defaultSize)
    let picture = try Sample.data([Sample.quarters()], .png).base64EncodedString()
    _ = try SVGFile(data: Sample.svg("<image width='100' height='50' href='data:image/png;base64,\(picture)'/>"))
}

private func grayWithAlpha(bits: Int) throws -> CGImage {
    let bytes = bits / 8, side = 64
    var data = Data()
    for y in 0..<side {
        for x in 0..<side { data.append(contentsOf: [UInt8](repeating: 40, count: bytes) + [UInt8](repeating: (x / 32 + y / 32) % 2 == 0 ? 255 : 0, count: bytes)) }
    }
    let provider = try #require(CGDataProvider(data: data as CFData))
    return try #require(CGImage(
        width: side, height: side, bitsPerComponent: bits, bitsPerPixel: bits * 2, bytesPerRow: side * bytes * 2,
        space: CGColorSpace(name: CGColorSpace.genericGrayGamma2_2)!, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue),
        provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent))
}

/// A gray PNG with transparency becomes an empty HEIC, and the tool says that it was successful. With 16 bits, the
/// tool cannot save it.
@Test(arguments: [8, 16])
func grayWithTransparencyToHEIC(bits: Int) async throws {
    let scratch = try Scratch()
    let file = try scratch.file("a.png", Sample.data([grayWithAlpha(bits: bits)], .png))
    let before = try Opened(file)
    #expect(before.color(0.25, 0.25).w == 1 && before.color(0.75, 0.25).w == 0)
    let after = try await result(file, .convert(.heic))
    #expect(isClose(after.color(0.25, 0.25), before.color(0.25, 0.25)))
}

/// The tool reads the size before it waits for its turn. Then it stretches a file that changed during the wait.
@Test func fileThatChangesDuringTheWait() async throws {
    let scratch = try Scratch()
    let file = try scratch.file("a.png", Sample.data([Sample.quarters(200, 100)], .png))
    let gate = Gate(places: 2)
    try await gate.enter(2)
    let task = Task { try await ImageWork.run(file, ImageRecipe(action: .convert(.jpg)), FileJobContext(), gate: gate) }
    try await Task.sleep(for: .milliseconds(300))
    try Sample.data([Sample.quarters(100, 200)], .png).write(to: file)
    gate.leave(2)
    let made = try await task.value.file
    #expect(try Opened(#require(made)).size == PixelSize(width: 100, height: 200))
}

/// The message says that a correct image is not an image.
@Test func symbolicLinkToAnImage() async throws {
    let scratch = try Scratch()
    let file = try scratch.file("a.png", Sample.data([Sample.quarters()], .png))
    let link = scratch.url.appending(path: "link.png")
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: file)
    #expect(await message(link, .convert(.jpg)).hasPrefix("No error"))
}

@Test func longImageName() async throws {
    let scratch = try Scratch()
    let file = try scratch.file(String(repeating: "n", count: 248) + ".png", Sample.data([Sample.quarters()], .png))
    #expect(await message(file, .resize(Resizing(size: .longestSide(20)))).hasPrefix("No error"))
}

/// Many links, each with many nested elements, need a deep stack. The stack of a background thread is small.
@Test func deepChainsAreRefused() async {
    await #expect(processExitsWith: .success) {
        let nested = { (inner: String) in String(repeating: "<g>", count: 90) + inner + String(repeating: "</g>", count: 90) }
        let body = (0..<95).map { "<g id='n\($0)'>" + nested("<use href='#n\($0 + 1)'/>") + "</g>" }.joined() + "<g id='n95'/><use href='#n0'/>"
        let data = Sample.svg(body)
        let result = await Task.detached { (try? SVGFile(data: data)) == nil }.value
        guard result else { exit(3) }
    }
}
