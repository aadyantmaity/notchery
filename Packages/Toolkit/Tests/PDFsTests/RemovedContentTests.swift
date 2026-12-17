import Core
import CoreGraphics
import Foundation
import PDFKit
import Testing
@testable import PDFs

/// Keeps page 1. Returns all text of the result and the size of the change in the look.
private func keepFirst(_ data: Data) async throws -> (text: String, change: Double) {
    let folder = try Folder()
    let url = try folder.add("A.pdf", data)
    let made = try await PDFJobs.split(PDFInput(url: url), plan: SplitPlan(mode: .keep, ranges: [1...1]), context: FileJobContext())
    var graph = PDFGraph()
    let source = try graph.load(PDFOpener.open(made[0]))
    var all = ""
    for object in graph.objects.values {
        all += "\(object.dict)\n"
        func add(_ value: PDFValue) {
            switch value {
            case .string(let text): all += String(decoding: text, as: UTF8.self) + "\n"
            case .array(let values): values.forEach(add)
            default: break
            }
        }
        object.dict.values.forEach(add)
        if case .original(let stream) = object.body { all += String(decoding: try DecodedStream(stream).data, as: UTF8.self) + "\n" }
    }
    withExtendedLifetime(source) {}
    return (all, difference(read(url), read(made[0])))
}

private func pdf(_ first: String, resources: String, page: String = "", catalog: String = "", _ extra: (inout RawPDF) -> Void = { _ in }) -> Data {
    var pdf = RawPDF()
    pdf.add(1, "<< /Type /Catalog /Pages 2 0 R \(catalog) >>")
    pdf.add(2, "<< /Type /Pages /Count 2 /Kids [100 0 R 102 0 R] /MediaBox [0 0 600 800] /Resources 4 0 R >>")
    pdf.add(4, "<< \(resources) >>")
    pdf.add(5, "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>")
    pdf.add(100, "<< /Type /Page /Parent 2 0 R /Contents 101 0 R \(page) >>")
    pdf.add(101, "", stream: Data(first.utf8))
    pdf.add(102, "<< /Type /Page /Parent 2 0 R /Contents 103 0 R >>")
    pdf.add(103, "", stream: Data("BT /F1 24 Tf 72 700 Td (two) Tj ET /Secret Do".utf8))
    pdf.add(300, "/Type /XObject /Subtype /Form /BBox [0 0 600 800] /Resources << /Font << /F1 5 0 R >> >>",
            stream: Data("BT /F1 24 Tf 72 600 Td (TOPSECRET) Tj ET".utf8))
    extra(&pdf)
    return pdf.data
}
private let words = "BT /F1 24 Tf 72 700 Td (public) Tj ET "
private let font = "/Font << /F1 5 0 R >>"
private let secret = "/XObject << /Secret 300 0 R >>"
private let form = "/Type /XObject /Subtype /Form /BBox [0 0 600 800]"

/// No data of the removed page 2 can be in the file with only page 1.
@Suite struct RemovedContentTests {
    @Test func blankPageWithoutContents() async throws {
        let result = try await keepFirst(pdf("", resources: font + secret) { $0.add(100, "<< /Type /Page /Parent 2 0 R >>") })
        #expect(!result.text.contains("TOPSECRET"))
    }

    /// Acrobat writes `/Data 1 0 R` in signatures. This refers to the full old document.
    @Test(arguments: [true, false]) func signatureRefersToTheOldCatalog(inheritsResources: Bool) async throws {
        let result = try await keepFirst(pdf(words, resources: font + (inheritsResources ? secret : ""), page: "/Annots [200 0 R]",
            catalog: "/AcroForm << /SigFlags 3 /Fields [200 0 R] >> /Outlines 210 0 R") {
            $0.add(200, "<< /Type /Annot /Subtype /Widget /FT /Sig /T (s) /Rect [0 0 0 0] /P 100 0 R /V 201 0 R >>")
            $0.add(201, "<< /Type /Sig /Filter /Adobe.PPKLite /Reference [ << /Type /SigRef /TransformMethod /DocMDP /Data 1 0 R /TransformParams << /Type /TransformParams /P 2 /V /1.2 >> >> ] >>")
            $0.add(210, "<< /Type /Outlines /First 211 0 R /Last 211 0 R /Count 1 >>")
            $0.add(211, "<< /Title (TOPSECRET chapter) /Parent 210 0 R /Dest [102 0 R /Fit] >>")
            if !inheritsResources {
                $0.add(2, "<< /Type /Pages /Count 2 /Kids [100 0 R 102 0 R] /MediaBox [0 0 600 800] >>")
                $0.add(100, "<< /Type /Page /Parent 2 0 R /Contents 101 0 R /Resources 4 0 R /Annots [200 0 R] >>")
            }
        })
        #expect(!result.text.contains("TOPSECRET"))
    }

    /// The font shares the resource list of the pages.
    @Test func type3FontWithTheResourcesOfThePage() async throws {
        let result = try await keepFirst(pdf(words + "BT /T3 30 Tf 100 300 Td (aa) Tj ET", resources: "/Font << /F1 5 0 R /T3 50 0 R >>" + secret) {
            $0.add(50, "<< /Type /Font /Subtype /Type3 /FontBBox [0 0 1000 1000] /FontMatrix [0.001 0 0 0.001 0 0] /CharProcs << /a 51 0 R >> /Encoding << /Type /Encoding /Differences [97 /a] >> /FirstChar 97 /LastChar 97 /Widths [1000] /Resources 4 0 R >>")
            $0.add(51, "", stream: Data("1000 0 0 0 750 750 d1 0 0 750 750 re f".utf8))
        })
        #expect(!result.text.contains("TOPSECRET"))
    }

    /// InDesign and Illustrator put a picture of page 1 into the XMP data of the document.
    @Test func thumbnailInTheMetadata() async throws {
        let folder = try Folder()
        let data = pdf(words, resources: font, catalog: "/Metadata 41 0 R") {
            $0.add(41, "/Type /Metadata /Subtype /XML", stream: Data("<x:xmpmeta xmlns:x='adobe:ns:meta/'><xmp:Thumbnails><rdf:Alt><rdf:li><xmpGImg:image>TOPSECRET</xmpGImg:image></rdf:li></rdf:Alt></xmp:Thumbnails></x:xmpmeta>".utf8))
        }
        let made = try await PDFJobs.split(PDFInput(url: folder.add("A.pdf", data)), plan: SplitPlan(mode: .remove, ranges: [1...1]), context: FileJobContext())
        var graph = PDFGraph()
        let source = try graph.load(PDFOpener.open(made[0]))
        let streams = try graph.objects.values.compactMap { if case .original(let stream) = $0.body { String(decoding: try DecodedStream(stream).data, as: UTF8.self) } else { nil } }
        withExtendedLifetime(source) {}
        #expect(!streams.contains { $0.contains("TOPSECRET") })
    }

    /// The mask has no resource list. Core Graphics then uses the list of the page, but the result has no such entry.
    @Test func softMaskWithoutResourcesLooksTheSame() async throws {
        let result = try await keepFirst(pdf(words + "/G1 gs 1 0 0 rg 100 100 300 300 re f",
            resources: font + "/ExtGState << /G1 << /SMask << /Type /Mask /S /Luminosity /G 305 0 R >> >> >> /XObject << /Secret 300 0 R /B 302 0 R >>") {
            $0.add(302, form, stream: Data("1 g 150 150 100 100 re f".utf8))
            $0.add(305, form + "/Group << /S /Transparency /CS /DeviceGray >>", stream: Data("/B Do".utf8))
        })
        #expect(result.change == 0)
    }

    /// `P` is usually the page of an annotation, but here it is the name of a state.
    @Test(arguments: ["P", "Parent", "Yes"]) func aStateWithAnUnusualName(_ state: String) async throws {
        let result = try await keepFirst(pdf(words, resources: font + secret, page: "/Annots [200 0 R]", catalog: "/AcroForm << /Fields [200 0 R] >>") {
            $0.add(200, "<< /Type /Annot /Subtype /Widget /FT /Btn /T (c) /Rect [9 9 99 99] /P 100 0 R /AS /\(state) /AP << /N << /\(state) 201 0 R >> >> >>")
            $0.add(201, "/Type /XObject /Subtype /Form /BBox [0 0 9 9] /Resources 4 0 R", stream: Data("0 0 9 9 re f".utf8))
        })
        #expect(!result.text.contains("TOPSECRET"))
    }

    /// An invoice must continue to calculate its total.
    @Test func formScriptsStay() async throws {
        let result = try await keepFirst(pdf(words, resources: font, page: "/Annots [200 0 R]", catalog: "/AcroForm << /Fields [200 0 R] /CO [200 0 R] >>") {
            $0.add(200, "<< /Type /Annot /Subtype /Widget /FT /Tx /T (total) /Rect [9 9 99 99] /P 100 0 R /AA << /C << /S /JavaScript /JS (AFSimple_Calculate) /Next << /S /GoTo /D [102 0 R /Fit] >> >> /K << /S /Hide /T (x) >> >> >>")
        })
        #expect(result.text.contains("AFSimple_Calculate") && !result.text.contains("Hide"))
    }

    /// A button for layers keeps the used layer and does not show the name of the other layer.
    @Test func layerButtonsStay() async throws {
        let result = try await keepFirst(pdf(words + "/OC /L1 BDC 0 0 9 9 re f EMC", resources: font + "/Properties << /L1 41 0 R /L2 40 0 R >>", page: "/Annots [200 0 R]",
            catalog: "/OCProperties << /OCGs [40 0 R 41 0 R] /D << /Order [40 0 R 41 0 R] >> >>") {
            $0.add(40, "<< /Type /OCG /Name (TOPSECRET) >>")
            $0.add(41, "<< /Type /OCG /Name (visible layer) >>")
            $0.add(200, "<< /Type /Annot /Subtype /Link /Rect [0 0 9 9] /A << /S /SetOCGState /State [/Toggle 40 0 R 41 0 R] >> >>")
        })
        #expect(result.text.contains("SetOCGState") && result.text.contains("visible layer") && !result.text.contains("TOPSECRET"))
    }

    private enum Rest: String, CaseIterable { case hideAction, bookmarkWithoutTarget, articleThread, thumbOfADrawing, unknownKind, colorNames, layerNames }
    /// Less probable places.
    @Test(arguments: 0..<7) func otherPlaces(_ number: Int) async throws {
        let rest = Rest.allCases[number]
        let link = "<< /Type /Annot /Subtype /Link /Rect [0 0 9 9] "
        let data = switch rest {
        case .hideAction: pdf(words, resources: font, page: "/Annots [201 0 R]") {
            $0.add(201, link + "/A << /S /Hide /T [203 0 R] >> >>")
            $0.add(203, "<< /FT /Tx /T (x) /V (TOPSECRET) /Kids [204 0 R] >>")
            $0.add(204, "<< /Type /Annot /Subtype /Widget /Parent 203 0 R /Rect [0 0 9 9] /P 102 0 R >>")
            $0.add(102, "<< /Type /Page /Parent 2 0 R /Contents 103 0 R /Annots [204 0 R] >>") }
        case .bookmarkWithoutTarget: pdf(words, resources: font, catalog: "/Outlines 210 0 R") {
            $0.add(210, "<< /Type /Outlines /First 211 0 R /Last 211 0 R /Count 1 >>")
            $0.add(211, "<< /Title (TOPSECRET chapter) /Parent 210 0 R /A << /S /GoTo /SD [305 0 R /Fit] >> >>")
            $0.add(305, "<< /Type /StructElem /S /P /Pg 102 0 R >>") }
        case .articleThread: pdf(words, resources: font, page: "/Annots [304 0 R]") {
            $0.add(304, link + "/A << /S /Thread /D 305 0 R >> >>")
            $0.add(305, "<< /Type /Thread /F 306 0 R /I << /Title (TOPSECRET) >> >>")
            $0.add(306, "<< /T 305 0 R /P 102 0 R /N 306 0 R /V 306 0 R /R [0 0 1 1] >>") }
        case .thumbOfADrawing: pdf(words + "/A Do", resources: font + "/XObject << /A 301 0 R >>") { $0.add(301, form + "/Thumb 300 0 R", stream: Data("0 0 9 9 re f".utf8)) }
        case .unknownKind: pdf(words, resources: font + "/Foo << /C1 300 0 R >>")
        case .colorNames: pdf(words, resources: font + "/ColorSpace << /C1 [/Separation /TOPSECRET /DeviceGray << /FunctionType 2 /Domain [0 1] /N 1 >>] >>")
        case .layerNames: pdf(words, resources: font, catalog: "/OCProperties << /OCGs [40 0 R] /D << /Order [40 0 R] /AS [<< /Event /View /Category [/View] /OCGs [40 0 R] >>] >> >>") { $0.add(40, "<< /Type /OCG /Name (TOPSECRET) >>") }
        }
        let result = try await keepFirst(data)
        #expect(!result.text.contains("TOPSECRET"), "\(rest)")
    }
}

/// The page shows a drawing at a tenth of its size. A stamp shows the same drawing at its full size.
@Test func compressionKeepsADrawingThatAStampAlsoUses() async throws {
    let folder = try Folder(), side = 1_200
    let detail = Data((0..<side * side).map { UInt8(($0 % side / 8 + $0 / side / 8) % 2 == 0 ? 0 : 240) ^ UInt8(truncatingIfNeeded: ($0 &* 7_919) >> 5) & 15 })
    func change(alsoSmall: Bool) async throws -> Double {
        let data = pdf(words + (alsoSmall ? "q 0.1 0 0 0.1 0 0 cm /A Do Q" : ""), resources: font + "/XObject << /A 301 0 R >>", page: "/Annots [304 0 R]") {
            $0.add(301, "/Type /XObject /Subtype /Form /BBox [0 0 500 500] /Resources << /XObject << /I 302 0 R >> >>", stream: Data("500 0 0 500 0 0 cm /I Do".utf8))
            $0.add(302, "/Type /XObject /Subtype /Image /Width 1200 /Height 1200 /ColorSpace /DeviceGray /BitsPerComponent 8", stream: detail)
            $0.add(304, "<< /Type /Annot /Subtype /Stamp /F 4 /Rect [50 150 550 650] /AP << /N 301 0 R >> >>")
        }
        let file = try folder.add(alsoSmall ? "A.pdf" : "B.pdf", data)
        let made = try #require(try await PDFJobs.compress(PDFInput(url: file), level: .balanced, context: FileJobContext()).file)
        return difference(read(file), read(made))
    }
    let alone = try await change(alsoSmall: false), both = try await change(alsoSmall: true)
    #expect(both < alone + 2, "\(both), and \(alone) if only the stamp shows the drawing")
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["NOTCH_PDFS"] != nil), .timeLimit(.minutes(9)))
func realEdits() async throws {
    let list = try String(contentsOfFile: ProcessInfo.processInfo.environment["NOTCH_PDFS"]!, encoding: .utf8).split(separator: "\n").map(String.init)
    let c = FileJobContext()
    var n = 0, smaller = 0
    for path in list.filter({ CGPDFDocument(URL(filePath: $0) as CFURL)?.numberOfPages ?? 0 > 1 }).enumerated().filter({ $0.offset % 2 == 0 }).map(\.element) {
        let folder = try Folder(), url = try folder.add("A.pdf", Data(contentsOf: URL(filePath: path))), i = PDFInput(url: url)
        guard let old = PDFDocument(url: url), !old.isLocked else { continue }
        n += 1
        let name = URL(filePath: path).lastPathComponent
        do {
            let merged = PDFDocument(url: try await PDFJobs.merge([i, i], context: c))!, turned = PDFDocument(url: try await PDFJobs.rotate(i, pages: nil, by: 90, context: c))!
            let numbered = PDFDocument(url: try await PDFJobs.addPageNumbers(i, PageNumbering(start: 77), context: c))!
            let packed = try await PDFJobs.compress(i, level: .balanced, context: c)
            if packed.file != nil { smaller += 1 }
            let small = packed.file.flatMap { PDFDocument(url: $0) }
            for page in Set([1, 2, old.pageCount]) {
                for offset in [0, old.pageCount] { if render(old, page: page).pixels != render(merged, page: page + offset).pixels { print("REALEDIT merge differs", name, page) } }
                let a = turned.page(at: page - 1)!; a.rotation -= 90
                if render(old, page: page).pixels != render(turned, page: page).pixels { print("REALEDIT rotate differs", name, page) }
                let d = difference(old, numbered, page: page); if d == 0 || d > 0.5 { print("REALEDIT number", name, page, d) }
                if numbered.page(at: page - 1)!.string?.contains(String(76 + page)) != true { print("REALEDIT number text missing", name, page) }
                if let small { let d = difference(old, small, page: page); if d > 1 { print("REALEDIT compress", name, page, d) } }
            }
        } catch { print("REALEDIT error", name, error.localizedDescription) }
    }
    print("REALEDIT files \(n), compressed \(smaller)")
}
