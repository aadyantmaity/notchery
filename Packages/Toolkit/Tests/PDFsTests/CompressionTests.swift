import Core
import Foundation
import PDFKit
import Testing
@testable import PDFs

private let context = FileJobContext()

@Suite struct CompressionTests {
    @Test(arguments: CompressionLevel.allCases) func shrinksPhotosAndKeepsText(level: CompressionLevel) async throws {
        let folder = try Folder()
        // One large photo on three pages. The file must not contain it three times.
        let data = Fixture.picture("/Width 1200 /Height 1500 /ColorSpace /DeviceRGB /BitsPerComponent 8 /Filter /DCTDecode", Fixture.jpeg(1200, 1500), pages: 3)
        let file = try folder.add("Photo.pdf", data)
        let result = try await PDFJobs.compress(PDFInput(url: file), level: level, context: context)
        let made = try #require(result.file)
        #expect(made.lastPathComponent == "Photo compressed.pdf")
        #expect(result.before == data.count)
        #expect(result.after == PDFOpener.byteCount(made))
        #expect(result.after < result.before / 2, "\(result)")
        #expect(texts(read(made)) == texts(read(file)))
        #expect(texts(read(made)) == ["Words beside it", "Words beside it", "Words beside it"])
        #expect(difference(read(file), read(made)) < 4)
    }

    @Test func handlesEveryKindOfPicture() async throws {
        let folder = try Folder()
        let pixels = Fixture.pixels(800, 1000)
        let mask = Data((0..<1000).flatMap { [UInt8](repeating: UInt8($0 * 255 / 1000), count: 800) })
        let gray = Data(stride(from: 0, to: pixels.count, by: 3).map { pixels[$0] })
        let samples = "/Width 800 /Height 1000 /BitsPerComponent 8"
        let files: [(String, Data)] = [
            ("raw", Fixture.picture("\(samples) /ColorSpace /DeviceRGB", pixels)),
            ("mask", Fixture.picture("\(samples) /ColorSpace /DeviceRGB /SMask 10 0 R", pixels, extra: ("\(samples) /ColorSpace /DeviceGray", mask))),
            ("gray", Fixture.picture("\(samples) /ColorSpace /DeviceGray", gray)),
            ("calibrated", Fixture.picture("\(samples) /ColorSpace [/CalRGB << /WhitePoint [0.95 1 1.09] /Gamma [1.8 1.8 1.8] >>]", pixels)),
            ("indexed", Fixture.picture("\(samples) /ColorSpace [/Indexed /DeviceRGB 255 <\(String(repeating: "1080F0", count: 256))>]", gray)),
            ("inverted", Fixture.picture("\(samples) /ColorSpace /DeviceGray /Decode [1 0]", gray)),
            ("cmyk", Fixture.picture("/Width 400 /Height 500 /BitsPerComponent 8 /ColorSpace /DeviceCMYK", Data(pixels.prefix(400 * 500 * 4)))),
        ]
        for (name, data) in files {
            let file = try folder.add("\(name).pdf", data)
            let result = try await PDFJobs.compress(PDFInput(url: file), level: .balanced, context: context)
            let made = try #require(result.file, "\(name)")
            #expect(texts(read(made)) == ["Words beside it"], "\(name)")
            #expect(difference(read(file), read(made)) < 3, "\(name): \(difference(read(file), read(made)))")
        }
    }

    /// Drawings with few colors stay exact if that file is smaller. JPEG would add marks.
    @Test func flatPicturesStayExact() throws {
        let pixels = Data((0..<400 * 400).flatMap { index -> [UInt8] in index % 400 < 200 ? [255, 255, 255] : [20, 60, 200] })
        let dict: PDFDict = ["Subtype": .name("Image"), "Width": .int(400), "Height": .int(400), "BitsPerComponent": .int(8), "ColorSpace": .name("DeviceRGB")]
        let shrunk = PDFGraph().shrink(dict, DecodedStream(data: pixels), shownAt: CGSize(width: 72, height: 72), isMask: false, level: .balanced)
        #expect(shrunk == nil || shrunk?.1.filter == "FlateDecode")
    }

    @Test func saysSoWhenItDoesNotHelp() async throws {
        let folder = try Folder()
        let file = try folder.add("Photo.pdf", Fixture.picture("/Width 1200 /Height 1500 /ColorSpace /DeviceRGB /BitsPerComponent 8 /Filter /DCTDecode", Fixture.jpeg(1200, 1500)))
        let once = try #require(try await PDFJobs.compress(PDFInput(url: file), level: .smallest, context: context).file)
        let original = try Data(contentsOf: once)
        let twice = try await PDFJobs.compress(PDFInput(url: once), level: .smallest, context: context)
        #expect(twice.file == nil)
        #expect(twice.after >= twice.before * 98 / 100)
        #expect(try Data(contentsOf: once) == original)
        #expect(folder.names == ["Photo compressed.pdf", "Photo.pdf"])
    }

    @Test func keepsLinksFormsAndBookmarks() async throws {
        let folder = try Folder()
        let file = try folder.add("A.pdf", Fixture.rich("A"))
        let made = read(try #require(try await PDFJobs.compress(PDFInput(url: file), level: .balanced, context: context).file))
        #expect(links(made, page: 1) == links(read(file), page: 1))
        #expect(fields(made, page: 1) == ["name=value of A"])
        #expect(bookmarks(made) == ["A start 1", "A middle 2", "-A end 3"])
        #expect(made.page(at: 0)!.label == "i")
        for page in 1...3 { #expect(difference(read(file), made, page: page) == 0) }
    }

    @Test func onlyReducesWhenItSavesEnough() {
        let size = CGSize(width: 72, height: 144)
        #expect(PDFGraph.reducedSize(width: 600, height: 1200, shownAt: size, pixelsPerInch: 150) == (150, 300))
        #expect(PDFGraph.reducedSize(width: 160, height: 320, shownAt: size, pixelsPerInch: 150) == (160, 320))
        #expect(PDFGraph.reducedSize(width: 600, height: 1200, shownAt: nil, pixelsPerInch: 150) == (600, 1200))
    }

    /// A picture in a drawing that has a scale, on a page that also has a scale.
    @Test func followsNestedDrawings() throws {
        var pdf = RawPDF()
        pdf.add(1, "<< /Type /Catalog /Pages 2 0 R >>")
        pdf.add(2, "<< /Type /Pages /Count 1 /Kids [3 0 R] /MediaBox [0 0 600 600] >>")
        pdf.add(3, "<< /Type /Page /Parent 2 0 R /Contents 4 0 R /Resources << /XObject << /Fm 5 0 R >> >> >>")
        pdf.add(4, "", stream: Data("q 2 0 0 2 0 0 cm /Fm Do Q q 0 3 -3 0 0 0 cm /Fm Do Q".utf8))
        pdf.add(5, "/Type /XObject /Subtype /Form /BBox [0 0 99 99] /Matrix [10 0 0 10 0 0] /Resources << /XObject << /Im 6 0 R /Fm 5 0 R >> >>",
                stream: Data("q 4 0 0 5 0 0 cm /Im Do Q /Fm Do".utf8))
        pdf.add(6, "/Type /XObject /Subtype /Image /Width 1 /Height 1 /BitsPerComponent 8 /ColorSpace /DeviceGray", stream: Data([0]))
        let document = try #require(CGPDFDocument(CGDataProvider(data: pdf.data as CFData)!))
        var placements = PicturePlacements()
        placements.scan(document.page(at: 1)!)
        // The drawing contains itself. Thus this also shows that the scan ends.
        #expect(placements.sizes.count == 1)
        #expect(placements.sizes.values.first!.width >= 120)
    }
}

@Suite struct StreamTests {
    @Test func faxPackingIsExact() throws {
        // A width that does not fill its last byte, with long and short groups.
        let width = 1003, height = 300, row = 126
        let bits = Data((0..<row * height).map { index -> UInt8 in
            let y = index / row
            let value: UInt8 = y % 50 < 10 ? 0xFF : y % 7 == 0 ? UInt8(truncatingIfNeeded: index &* 73) : 0
            return index % row == row - 1 ? value & 0b1110_0000 : value
        })
        let fax = try #require(StreamCoding.fax(bits, width: width, height: height))
        var graph = PDFGraph()
        let picture = graph.add(["Type": .name("XObject"), "Subtype": .name("Image")], body: .data(bits))
        let catalog = graph.add(["X": .ref(picture)])
        graph.setPages([graph.add(["Type": .name("Page"), "MediaBox": .array([.int(0), .int(0), .int(9), .int(9)])])], in: catalog)
        let folder = try Folder()
        let url = folder.url.appending(path: "a.pdf")
        try graph.write(to: url, catalog: catalog) { _, object, _ in (object.dict, fax) }
        let document = try #require(CGPDFDocument(url as CFURL))
        var stream: CGPDFStreamRef?
        #expect(CGPDFDictionaryGetStream(document.catalog!, "X", &stream))
        #expect(try DecodedStream(stream!).data.prefix(bits.count) == bits)
    }

    @Test(arguments: [
        "/BitsPerComponent 1 /ColorSpace /DeviceGray", "/ImageMask true", "/BitsPerComponent 1 /ColorSpace /DeviceGray /Decode [1 0]",
        "/BitsPerComponent 1 /ColorSpace [/Indexed /DeviceRGB 1 <FF0000 0000FF>]",
    ]) func scansKeepTheirLook(_ kind: String) async throws {
        let folder = try Folder()
        let bits = Data((0..<100 * 1000).map { $0 / 100 / 30 % 2 == 0 ? 0xF0 : 0x3F })
        let file = try folder.add("Scan.pdf", Fixture.picture("/Width 800 /Height 1000 \(kind)", bits))
        let made = try await PDFJobs.rotate(PDFInput(url: file), pages: [], by: 90, context: context)
        #expect(difference(read(file), read(made)) == 0)
        #expect(PDFOpener.byteCount(made) < 10_000)
        // The same test again, but the input is fax data.
        let again = try await PDFJobs.rotate(PDFInput(url: made), pages: [], by: 90, context: context)
        #expect(difference(read(file), read(again)) == 0)
    }

    /// The app unpacks JBIG2 during the read. The page here is fully black, which needs no picture data.
    @Test func jbig2KeepsItsLook() async throws {
        let folder = try Folder()
        func number(_ value: UInt32) -> Data { withUnsafeBytes(of: value.bigEndian) { Data($0) } }
        let page = number(0) + Data([0x30, 0, 1]) + number(19) + number(64) + number(64) + number(0) + number(0) + Data([0x04, 0, 0])
        let file = try folder.add("Scan.pdf", Fixture.picture("/Width 64 /Height 64 /BitsPerComponent 1 /ColorSpace /DeviceGray /Filter /JBIG2Decode", page))
        let made = try await PDFJobs.rotate(PDFInput(url: file), pages: [], by: 90, context: context)
        #expect(difference(read(file), read(made)) == 0)
    }

    @Test func predictedPixelsAreExact() async throws {
        let folder = try Folder()
        let pixels = Fixture.pixels(300, 200, noise: 0)
        let packed = try #require(StreamCoding.deflatePredicted(pixels, columns: 300, colors: 3))
        #expect(packed.data.count < StreamCoding.deflate(pixels).data.count)
        let parameters = "/Filter /FlateDecode /DecodeParms << /Predictor 15 /Colors 3 /Columns 300 >>"
        let file = try folder.add("A.pdf", Fixture.picture("/Width 300 /Height 200 /BitsPerComponent 8 /ColorSpace /DeviceRGB \(parameters)", packed.data))
        let plain = try folder.add("B.pdf", Fixture.picture("/Width 300 /Height 200 /BitsPerComponent 8 /ColorSpace /DeviceRGB", pixels))
        #expect(difference(read(file), read(plain)) == 0)
        let made = try await PDFJobs.rotate(PDFInput(url: file), pages: [], by: 90, context: context)
        #expect(difference(read(made), read(plain)) == 0)
        #expect(Double(PDFOpener.byteCount(made)) < Double(packed.data.count) * 1.2 + 2000)
    }

    @Test func valuesAreWrittenAsPDFWantsThem() {
        func text(_ value: PDFValue) -> String {
            var output = Data()
            PDFGraph.append(value, to: &output, numbers: [7: 3])
            return String(decoding: output, as: UTF8.self)
        }
        #expect(text(.real(0.00001234)) == "0.00001234")
        #expect(text(.real(-12.5)) == "-12.5")
        #expect(text(.real(1e20)) == "100000000000000000000")
        #expect(text(.real(.nan)) == "0")
        #expect(text(.name("A B#(c)")) == "/A#20B#23#28c#29")
        #expect(text(.string(Data("a(b)\\\r".utf8))) == "(a\\(b\\)\\\\\\r)")
        #expect(text(.array([.ref(7), .ref(8), .bool(true)])) == "[3 0 R null true]")
        #expect(text(.dict(["B": .int(1), "A": .null])) == "<</B 1>>")
        #expect(PDFGraph.text("né") == Data([0xFE, 0xFF, 0, 0x6E, 0, 0xE9]))
    }
}
