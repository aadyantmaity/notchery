import AppKit
import Core
import CoreImage
import Foundation
import Testing
@testable import Encoders

private func read(_ image: CIImage) -> String? {
    let detector = CIDetector(ofType: CIDetectorTypeQRCode, context: nil, options: [CIDetectorAccuracy: CIDetectorAccuracyHigh])
    return (detector?.features(in: image).first as? CIQRCodeFeature)?.messageString
}

private func temporaryFolder() throws -> URL {
    let folder = FileManager.default.temporaryDirectory.appending(path: "encoders-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    return folder
}

@Test(arguments: ["https://example.com/a?b=c", "Hi", "héllo 👋", String(repeating: "Long text. ", count: 60)])
func savedCodesCanBeScanned(text: String) async throws {
    let folder = try temporaryFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let code = try QRCode(text)
    for format in [QRCode.Format.png, .svg] {
        let file = try await FileJobContext().write(in: folder, name: "QR code", extension: format.rawValue) { try code.write(format, to: $0) }
        // Here, AppKit draws the SVG. Thus this reads the vector file and not our own pixels.
        let picture = try #require(NSImage(contentsOf: file))
        var frame = CGRect(x: 0, y: 0, width: 1024, height: 1024)
        let image = try #require(picture.cgImage(forProposedRect: &frame, context: nil, hints: nil))
        #expect(read(CIImage(cgImage: image)) == text, "\(format)")
    }
}

@Test func svgIsVectorWithABorder() throws {
    let code = try QRCode("https://example.com")
    let svg = code.svg
    #expect(!svg.contains("<image") && !svg.contains("base64"))
    #expect(svg.contains("viewBox=\"0 0 \(code.size + 8) \(code.size + 8)\""))
    // The pattern in the top left corner starts with seven black squares, after a border of four.
    #expect(svg.contains("<path d=\"M4 4h7v1h-7z"))
    _ = try XMLDocument(xmlString: svg)
}

@Test func savingTwiceKeepsBothFiles() async throws {
    let folder = try temporaryFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    for text in ["one", "two"] {
        let code = try QRCode(text)
        _ = try await FileJobContext().write(in: folder, name: "QR code", extension: "svg") { try code.write(.svg, to: $0) }
    }
    #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted() == ["QR code 2.svg", "QR code.svg"])
    #expect(try String(contentsOf: folder.appending(path: "QR code.svg"), encoding: .utf8) == QRCode("one").svg)
}

@Test func pngSquaresAreWholePixels() throws {
    let code = try QRCode("Hi")
    let image = try #require(code.image())
    #expect(image.width >= 1024 && image.width == image.height && image.width % (code.size + 8) == 0)
}

@Test func longTextIsRefusedClearly() throws {
    #expect(try QRCode(String(repeating: "a", count: QRCode.mostBytes)).size == 177)
    #expect(try QRCode(String(repeating: "é", count: 1400)).size <= 177)
    #expect(throws: Problem("Too long for a QR code. This is \(2954.formatted()) bytes, and the most that fits is \(2953.formatted()).")) {
        try QRCode(String(repeating: "a", count: 2954))
    }
    #expect(throws: Problem("Type some text or a link.")) { try QRCode("") }
}
