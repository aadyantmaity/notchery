import AppKit
import Core
import Foundation
import PDFKit
@testable import PDFs

/// A folder that the test removes when it ends.
final class Folder {
    let url: URL
    init() throws {
        url = FileManager.default.temporaryDirectory.appending(path: "pdfs-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }
    deinit { try? FileManager.default.removeItem(at: url) }

    func add(_ name: String, _ data: Data) throws -> URL {
        let file = url.appending(path: name)
        try data.write(to: file)
        return file
    }
    var names: [String] { ((try? FileManager.default.contentsOfDirectory(atPath: url.path)) ?? []).sorted() }
}

/// Writes PDFs directly. Thus tests can contain data that PDFKit would never make.
struct RawPDF {
    var objects: [Int: Data] = [:]
    var version = "1.7"

    mutating func add(_ number: Int, _ text: String) { objects[number] = Data(text.utf8) }
    mutating func add(_ number: Int, _ dict: String, stream: Data) {
        objects[number] = Data("<< \(dict) /Length \(stream.count) >>\nstream\n".utf8) + stream + Data("\nendstream".utf8)
    }

    /// Object 1 is the catalog. Object 9 is the document information, if there is any.
    var data: Data {
        var output = Data("%PDF-\(version)\n".utf8)
        var places: [Int: Int] = [:]
        for (number, body) in objects.sorted(by: { $0.key < $1.key }) {
            places[number] = output.count
            output += Data("\(number) 0 obj\n".utf8) + body + Data("\nendobj\n".utf8)
        }
        let start = output.count, size = objects.keys.max()! + 1
        output += Data("xref\n0 \(size)\n0000000000 65535 f \n".utf8)
        for number in 1..<size {
            output += Data((places[number].map { String(format: "%010d 00000 n \n", $0) } ?? "0000000000 00000 f \n").utf8)
        }
        let info = objects[9] == nil ? "" : "/Info 9 0 R"
        return output + Data("trailer\n<< /Size \(size) /Root 1 0 R \(info) >>\nstartxref\n\(start)\n%%EOF\n".utf8)
    }
}

enum Fixture {
    /// `count` upright pages with the text "Alpha page 1" and higher, and no other content.
    static func plain(_ name: String = "Alpha", pages count: Int) -> Data {
        var pdf = RawPDF()
        pdf.add(1, "<< /Type /Catalog /Pages 2 0 R >>")
        pdf.add(2, "<< /Type /Pages /Count \(count) /Kids [\((0..<count).map { "\(100 + $0 * 2) 0 R" }.joined(separator: " "))] "
            + "/MediaBox [0 0 595 842] /Resources << /Font << /F1 5 0 R >> >> >>")
        pdf.add(5, "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>")
        for index in 0..<count {
            pdf.add(100 + index * 2, "<< /Type /Page /Parent 2 0 R /Contents \(101 + index * 2) 0 R >>")
            pdf.add(101 + index * 2, "", stream: Data("BT /F1 24 Tf 72 700 Td (\(name) page \(index + 1)) Tj ET".utf8))
        }
        return pdf.data
    }

    /// Three pages that use most of the functions of a PDF:
    /// Page 1 has a rotation of 90 degrees and a crop box that does not start at 0,0. Its drawing settings are
    /// different at its end. It has two links to page 3 (one direct, one by name), one to page 2 and one to the web.
    /// It has the field "name".
    /// Page 2 is landscape and has the field "city".
    /// Page 3 gets its size from the page tree, and is upside down.
    static func rich(_ name: String) -> Data {
        var pdf = RawPDF()
        pdf.add(1, """
        << /Type /Catalog /Pages 2 0 R /Lang (en) /Outlines 20 0 R /Names << /Dests 25 0 R /EmbeddedFiles 26 0 R >>
        /AcroForm << /Fields [30 0 R 31 0 R] /DA (/F1 12 Tf 0 g) /DR << /Font << /F1 5 0 R >> >> >>
        /OCProperties << /OCGs [40 0 R] /D << /OFF [40 0 R] /Order [40 0 R] >> >>
        /PageLabels << /Nums [0 << /S /r >>] >> >>
        """)
        pdf.add(2, "<< /Type /Pages /Count 3 /Kids [3 0 R 10 0 R] /MediaBox [0 0 595 842] /Rotate 180 /Resources << /Font << /F1 5 0 R >> /Properties << /L 40 0 R >> >> >>")
        pdf.add(10, "<< /Type /Pages /Parent 2 0 R /Count 2 /Kids [4 0 R 6 0 R] >>")
        pdf.add(3, "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 700 900] /CropBox [100 50 600 850] /Rotate 90 /Contents [11 0 R 12 0 R] "
            + "/Annots [14 0 R 15 0 R 16 0 R 17 0 R 30 0 R] >>")
        pdf.add(4, "<< /Type /Page /Parent 10 0 R /MediaBox [0 0 842 595] /Rotate 0 /Contents 13 0 R /Annots [31 0 R] >>")
        pdf.add(6, "<< /Type /Page /Parent 10 0 R /Contents 18 0 R >>")
        pdf.add(5, "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>")
        pdf.add(9, "<< /Title (Title of \(name)) >>")
        pdf.add(11, "", stream: Data("q 1 0 0 1 10 0 cm BT /F1 24 Tf 120 700 Td (\(name) one) Tj ET Q".utf8))
        pdf.add(12, "", stream: Data("0.5 0 0 0.5 40 40 cm q 2 0 0 2 0 0 cm /OC /L BDC EMC".utf8))
        pdf.add(13, "", stream: Data("BT /F1 24 Tf 72 400 Td (\(name) two secret) Tj ET".utf8))
        pdf.add(18, "", stream: Data("BT /F1 24 Tf 72 700 Td (\(name) three) Tj ET".utf8))
        let link = "<< /Type /Annot /Subtype /Link /Border [0 0 0]"
        pdf.add(14, "\(link) /Rect [120 690 300 730] /Dest [6 0 R /XYZ 0 800 0] >>")
        pdf.add(15, "\(link) /Rect [120 600 300 630] /A << /S /URI /URI (https://example.com/\(name)) >> >>")
        pdf.add(16, "\(link) /Rect [120 500 300 530] /A << /S /GoTo /D (third) >> >>")
        pdf.add(17, "\(link) /Rect [120 400 300 430] /Dest [4 0 R /Fit] >>")
        pdf.add(20, "<< /Type /Outlines /First 21 0 R /Last 22 0 R /Count 3 >>")
        pdf.add(21, "<< /Title (\(name) start) /Parent 20 0 R /Next 22 0 R /Dest [3 0 R /Fit] >>")
        pdf.add(22, "<< /Title (\(name) middle) /Parent 20 0 R /Prev 21 0 R /Dest [4 0 R /Fit] /First 23 0 R /Last 23 0 R /Count 1 >>")
        pdf.add(23, "<< /Title (\(name) end) /Parent 22 0 R /Dest (third) >>")
        pdf.add(25, "<< /Names [(third) << /D [6 0 R /XYZ 0 700 0] >>] >>")
        pdf.add(26, "<< /Names [(notes.txt) << /Type /Filespec /F (notes.txt) /EF << /F 27 0 R >> >>] >>")
        pdf.add(27, "/Type /EmbeddedFile", stream: Data("notes of \(name)".utf8))
        let field = "<< /Type /Annot /Subtype /Widget /FT /Tx /Rect [120 200 300 220]"
        pdf.add(30, "\(field) /T (name) /V (value of \(name)) /P 3 0 R >>")
        pdf.add(31, "\(field) /T (city) /V (city of \(name)) /P 4 0 R >>")
        pdf.add(40, "<< /Type /OCG /Name (Layer of \(name)) >>")
        return pdf.data
    }

    /// One page with some text and a picture of 400 by 500 points.
    static func picture(_ dict: String, _ data: Data, pages: Int = 1, extra: (String, Data)? = nil) -> Data {
        var pdf = RawPDF()
        pdf.add(1, "<< /Type /Catalog /Pages 2 0 R >>")
        pdf.add(2, "<< /Type /Pages /Count \(pages) /Kids [\((0..<pages).map { "\(100 + $0) 0 R" }.joined(separator: " "))] /MediaBox [0 0 595 842] "
            + "/Resources << /Font << /F1 5 0 R >> /XObject << /Im 8 0 R >> >> >>")
        pdf.add(5, "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>")
        pdf.add(6, "", stream: Data("BT /F1 24 Tf 120 700 Td (Words beside it) Tj ET q 400 0 0 500 100 100 cm /Im Do Q".utf8))
        pdf.add(8, "/Type /XObject /Subtype /Image \(dict)", stream: data)
        if let extra { pdf.add(9 + 1, "/Type /XObject /Subtype /Image \(extra.0)", stream: extra.1) }
        for page in 0..<pages { pdf.add(100 + page, "<< /Type /Page /Parent 2 0 R /Contents 6 0 R >>") }
        return pdf.data
    }

    /// Color gradients with noise, with three bytes for each pixel.
    static func pixels(_ width: Int, _ height: Int, noise: Int = 15) -> Data {
        var random: UInt64 = 1
        var bytes = [UInt8]()
        bytes.reserveCapacity(width * height * 3)
        for y in 0..<height {
            for x in 0..<width {
                random = random &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
                let extra = noise == 0 ? 0 : Int(random >> 60) % noise
                bytes += [UInt8(x * 230 / width + extra), UInt8(y * 230 / height + extra), UInt8((x / 40 + y / 40) % 2 * 180 + extra)]
            }
        }
        return Data(bytes)
    }

    static func image(_ pixels: Data, _ width: Int, _ height: Int) -> CGImage {
        CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 24, bytesPerRow: width * 3,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: [], provider: CGDataProvider(data: pixels as CFData)!,
                decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
    }

    static func jpeg(_ width: Int, _ height: Int, quality: Double = 0.92) -> Data {
        NSBitmapImageRep(cgImage: image(pixels(width, height), width, height))
            .representation(using: .jpeg, properties: [.compressionFactor: quality])!
    }

    static func protect(_ data: Data, user: String?, owner: String, at url: URL) {
        var options: [PDFDocumentWriteOption: Any] = [.ownerPasswordOption: owner, .accessPermissionsOption: 0]
        options[.userPasswordOption] = user
        PDFDocument(data: data)!.write(to: url, withOptions: options)
    }
}

// MARK: Looking at results

func read(_ url: URL) -> PDFDocument { PDFDocument(data: try! Data(contentsOf: url))! }

/// The targets of the links on a page. Each is a page number from 1, or an address.
func links(_ document: PDFDocument, page: Int) -> [String] {
    document.page(at: page - 1)!.annotations.filter { $0.type == "Link" }.map { link in
        link.url?.absoluteString ?? link.destination?.page.map { "page \(document.index(for: $0) + 1)" } ?? "nowhere"
    }
}

/// "field name=value" for a page.
func fields(_ document: PDFDocument, page: Int) -> [String] {
    document.page(at: page - 1)!.annotations.filter { $0.type == "Widget" }.map { "\($0.fieldName ?? "")=\($0.widgetStringValue ?? "")" }
}

/// Bookmarks with their page and depth, such as "- Start 1".
func bookmarks(_ document: PDFDocument) -> [String] {
    func list(_ outline: PDFOutline, _ depth: Int) -> [String] {
        (0..<outline.numberOfChildren).flatMap { index -> [String] in
            let child = outline.child(at: index)!
            let page = child.destination?.page.map { String(document.index(for: $0) + 1) } ?? "none"
            return [String(repeating: "-", count: depth) + "\(child.label ?? "") \(page)"] + list(child, depth + 1)
        }
    }
    return document.outlineRoot.map { list($0, 0) } ?? []
}

func texts(_ document: PDFDocument) -> [String] { (0..<document.pageCount).map { document.page(at: $0)!.string ?? "" } }

/// The visible page after rotation, on white, with four bytes for each pixel.
func render(_ document: PDFDocument, page: Int) -> (pixels: [UInt8], width: Int, height: Int) {
    let page = document.page(at: page - 1)!
    let box = page.bounds(for: .cropBox)
    let isTurned = page.rotation % 180 != 0
    let width = Int(isTurned ? box.height : box.width), height = Int(isTurned ? box.width : box.height)
    var pixels = [UInt8](repeating: 255, count: width * height * 4)
    pixels.withUnsafeMutableBytes { bytes in
        let context = CGContext(data: bytes.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        page.draw(with: .cropBox, to: context)
    }
    return (pixels, width, height)
}

/// The average difference of each color value, from 0 to 255.
func difference(_ first: PDFDocument, _ second: PDFDocument, page: Int = 1) -> Double {
    let first = render(first, page: page), second = render(second, page: page)
    guard first.width == second.width, first.height == second.height else { return 255 }
    return zip(first.pixels, second.pixels).reduce(0.0) { $0 + abs(Double($1.0) - Double($1.1)) } / Double(first.pixels.count)
}

/// A key of the catalog from Core Graphics. This shows the data that other readers see.
func catalog(_ url: URL) -> CGPDFDictionaryRef { CGPDFDocument(url as CFURL)!.catalog! }
